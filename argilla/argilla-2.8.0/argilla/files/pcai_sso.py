"""
PCAI SSO bridge for Argilla.

On HPE PCAI the Istio gateway oauth2-proxy ext_authz replaces the request Authorization
header with the user Keycloak token, so Argilla never sees its own login token and answers
401. In the PCAI deployment oauth2-proxy injects the Keycloak ID token (typ "ID", aud and
azp both the client id); an access token (typ "Bearer") is accepted as well. This ASGI
wrapper sits in front of argilla_server:app:

  * Authorization: Bearer <valid Argilla JWT>  -> passed through unchanged
  * Authorization: Bearer <Keycloak ID/access JWT> -> signature verified against the realm
    JWKS (RS256/384/512, issuer, exp, aud, azp, typ in {ID, Bearer}, not a
    service-account token); the user is looked up / created in Argilla by deterministic
    identity and the header is replaced with an Argilla token for that user
  * anything else                               -> passed through unchanged

Security model:
  * Identity binding is by (issuer, subject): the Argilla username for an SSO user is
    derived only from sha256(issuer + "\0" + sub), never from preferred_username/email.
    An existing local account (including the built-in bootstrap owner) is therefore never
    adopted by username. The Argilla username looks like pcai-sso-<16 hex>.
  * Keycloak tokens must be user ID or access tokens minted for this deployment: issuer,
    exp, typ in {ID, Bearer}, configured audience (PCAI_SSO_AUDIENCE) and authorized
    party (PCAI_SSO_CLIENT_ID) are required, and service-account tokens are rejected.
    The PCAI ID token has aud = azp = the OIDC client id (ua). The bridge refuses to
    start when the audience or client id is unset/placeholder.
  * Role/workspace grants from tokens are OFF by default (the injected ID token normally
    carries no role claims). With PCAI_SSO_ALLOW_ROLE_SYNC=true, only client roles of
    PCAI_SSO_CLIENT_ID named argilla_role:<owner|admin|annotator> or
    argilla_workspace:<name> are honoured, and workspace names must be listed in
    PCAI_SSO_WORKSPACES. Realm roles are ignored. If the token carries no roles claim
    for the configured client (e.g. the ID token has no client-roles mapper), sync is
    skipped rather than demoting the user. When roles are present, Keycloak is
    authoritative for the user role and workspace membership.
  * New users get PCAI_SSO_DEFAULT_ROLE (default: annotator) and the configured
    workspaces. Owner/admin is never granted implicitly.
  * The translated-token cache is keyed by sha256(Keycloak token) (never the raw token),
    is LRU-bounded (PCAI_SSO_CACHE_MAX, default 1000) and entries expire after 300 s.
    The cache is cleared when a synced role/workspace membership changes.

Env:
  PCAI_SSO_ISSUER          https://keycloak.<domain>/realms/UA  (required; https only
                           unless PCAI_SSO_ALLOW_HTTP=true for a test environment)
  PCAI_SSO_AUDIENCE        expected "aud" value (required; the PCAI ID token has aud =
                           the OIDC client id, e.g. ua; the chart defaults it to the
                           OIDC client id)
  PCAI_SSO_CLIENT_ID       expected "azp" / Keycloak client id (required; the chart
                           defaults it to ezua.oidc.client_id)
  PCAI_SSO_WORKSPACES      comma separated allowed workspaces    (default: "default")
  PCAI_SSO_USERNAME_CLAIM  claim used only for the display name   (default preferred_username)
  PCAI_SSO_DEFAULT_ROLE    role for newly created users          (default annotator)
  PCAI_SSO_ALLOW_ROLE_SYNC honour client role grants (true/false, default false)
  PCAI_SSO_ALLOW_HTTP      allow an http:// issuer (test only, default false)
  PCAI_SSO_CACHE_MAX       max cached token translations         (default 1000)

If Keycloak discovery fails at start-up (CA, DNS, Keycloak down), only the native
Sign in with Keycloak button is disabled; the server still starts.

Run with: UVICORN_APP=pcai_sso:app
"""

import asyncio
import hashlib
import logging
import os
import re
import time
import urllib.parse
from collections import OrderedDict

import httpx
from jose import jwt as jose_jwt
from jose.exceptions import JWTError

log = logging.getLogger("pcai_sso")
if not log.handlers:
    _h = logging.StreamHandler()
    _h.setFormatter(logging.Formatter("%(levelname)s:     [pcai_sso] %(message)s"))
    log.addHandler(_h)
    log.setLevel(logging.INFO)
    log.propagate = False


def _env_flag(name: str, default: bool = False) -> bool:
    raw = os.getenv(name)
    if raw is None or raw.strip() == "":
        return default
    value = raw.strip().lower()
    if value in ("1", "true", "yes", "on"):
        return True
    if value in ("0", "false", "no", "off"):
        return False
    raise RuntimeError(f"{name} must be a boolean (true/false), got {raw!r}")


def _env_int(name: str, default: int) -> int:
    raw = os.getenv(name)
    if raw is None or raw.strip() == "":
        return default
    try:
        value = int(raw.strip())
    except ValueError as exc:
        raise RuntimeError(f"{name} must be an integer, got {raw!r}") from exc
    if value < 1:
        raise RuntimeError(f"{name} must be >= 1, got {value}")
    return value


_PLACEHOLDER_RE = re.compile(r"\$\{[^}]+\}")
_HOSTNAME_RE = re.compile(
    r"^(?=.{1,253}$)([A-Za-z0-9]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?)"
    r"(\.[A-Za-z0-9]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?)*$"
)
_WORKSPACE_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$")
_SSO_USERNAME_PREFIX = "pcai-sso-"


def _configured(value: str) -> bool:
    """True when an env value is set and is not an unsubstituted PLACEHOLDER token."""
    value = (value or "").strip()
    return bool(value) and not _PLACEHOLDER_RE.search(value)


def _validate_issuer(raw: str, allow_http: bool) -> str:
    """Validate PCAI_SSO_ISSUER before it is ever used in an outbound request.

    Rejects non-http(s) schemes, embedded credentials, unsubstituted placeholders and
    malformed hosts (the SSRF/reachability guard for the discovery and JWKS URLs)."""
    issuer = (raw or "").strip().rstrip("/")
    if not issuer:
        raise RuntimeError("PCAI_SSO_ISSUER is not set: refusing to start the SSO bridge")
    if any(ch.isspace() for ch in issuer):
        raise RuntimeError("PCAI_SSO_ISSUER must not contain whitespace")
    try:
        parsed = urllib.parse.urlsplit(issuer)
        _ = parsed.port  # validates a malformed :port
    except ValueError as exc:
        raise RuntimeError(f"PCAI_SSO_ISSUER is not a valid URL: {exc}") from exc
    allowed_schemes = ("http", "https") if allow_http else ("https",)
    if parsed.scheme not in allowed_schemes:
        raise RuntimeError(
            f"PCAI_SSO_ISSUER must use {' or '.join(allowed_schemes)} (got {parsed.scheme!r}); "
            "set PCAI_SSO_ALLOW_HTTP=true only for a test environment"
        )
    if not parsed.hostname or parsed.username is not None or parsed.password is not None:
        raise RuntimeError("PCAI_SSO_ISSUER must be an absolute URL with a host and no credentials")
    if parsed.query or parsed.fragment:
        raise RuntimeError("PCAI_SSO_ISSUER must not contain a query string or fragment")
    if not _HOSTNAME_RE.match(parsed.hostname):
        raise RuntimeError(
            f"PCAI_SSO_ISSUER has an invalid or unsubstituted hostname: {parsed.hostname!r}"
        )
    return issuer


def _parse_allowed_workspaces(raw: str) -> list:
    names = [w.strip() for w in (raw or "").split(",") if w.strip()]
    if not names:
        names = ["default"]
    if len(names) > 50:
        raise RuntimeError("PCAI_SSO_WORKSPACES lists more than 50 workspaces")
    bad = [w for w in names if not _WORKSPACE_RE.match(w)]
    if bad:
        raise RuntimeError(f"PCAI_SSO_WORKSPACES contains invalid workspace name(s): {bad!r}")
    return names


ALLOW_HTTP = _env_flag("PCAI_SSO_ALLOW_HTTP", False)
ALLOW_ROLE_SYNC = _env_flag("PCAI_SSO_ALLOW_ROLE_SYNC", False)
ISSUER = _validate_issuer(os.getenv("PCAI_SSO_ISSUER", ""), ALLOW_HTTP)
AUDIENCE = os.getenv("PCAI_SSO_AUDIENCE", "").strip()
CLIENT_ID = os.getenv("PCAI_SSO_CLIENT_ID", "").strip()
if not _configured(AUDIENCE):
    AUDIENCE = ""
if not _configured(CLIENT_ID):
    CLIENT_ID = ""
if not AUDIENCE or not CLIENT_ID:
    raise RuntimeError(
        "PCAI_SSO_AUDIENCE and PCAI_SSO_CLIENT_ID must both be configured: refusing to start "
        "the SSO bridge without audience (aud) and authorized-party (azp) verification. "
        "Set ezua.sso.audience to the expected aud (the OIDC client id on PCAI, e.g. ua) and "
        "ezua.sso.clientId to the client id; see porting.md."
    )
JWKS_URL = f"{ISSUER}/protocol/openid-connect/certs"
ALLOWED_WORKSPACES = _parse_allowed_workspaces(os.getenv("PCAI_SSO_WORKSPACES", "default"))
USERNAME_CLAIM = os.getenv("PCAI_SSO_USERNAME_CLAIM", "preferred_username").strip() or "preferred_username"
DEFAULT_ROLE_NAME = os.getenv("PCAI_SSO_DEFAULT_ROLE", "annotator").strip().lower() or "annotator"
CACHE_MAX = _env_int("PCAI_SSO_CACHE_MAX", 1000)
BUILTIN_OWNER_USERNAME = (os.getenv("USERNAME") or "").strip()


from argilla_server.security.settings import settings as _security_settings  # noqa: E402


def _preflight_native_oauth() -> None:
    """Argilla builds its Keycloak provider during start-up and exits if Keycloak OIDC
    discovery fails (bad CA, DNS, Keycloak down). Check first and, if it is unreachable,
    disable only the Sign in with Keycloak button so the server still starts."""
    cfg = _security_settings.oauth_cfg
    if not cfg or not os.path.exists(cfg):
        return
    url = f"{ISSUER}/.well-known/openid-configuration"
    last = None
    for _ in range(3):
        try:
            httpx.get(url, timeout=10).raise_for_status()
            return
        except (httpx.HTTPError, OSError) as e:
            # Best-effort reachability probe: failures are intentionally swallowed here
            # and handled after the loop by disabling the native button only.
            last = e
            time.sleep(3)
    log.error(
        "Keycloak OIDC discovery failed (%s): %s -- Sign in with Keycloak disabled. "
        "Check ezua.sso.issuer and ezua.sso.caCert.", url, last
    )
    _security_settings.oauth_cfg = "/nonexistent/oauth.yaml"


_preflight_native_oauth()

from argilla_server import app as argilla_app  # noqa: E402
from argilla_server.contexts import accounts  # noqa: E402
from argilla_server.database import AsyncSessionLocal  # noqa: E402
from argilla_server.enums import UserRole  # noqa: E402
from argilla_server.errors import UnauthorizedError  # noqa: E402
from argilla_server.errors.future import NotUniqueError  # noqa: E402
from argilla_server.models import Workspace, WorkspaceUser  # noqa: E402
from argilla_server.security.authentication.jwt import JWT  # noqa: E402

try:
    DEFAULT_ROLE = UserRole(DEFAULT_ROLE_NAME)
except ValueError as exc:
    raise RuntimeError(
        f"PCAI_SSO_DEFAULT_ROLE must be one of {[r.value for r in UserRole]!r}, got {DEFAULT_ROLE_NAME!r}"
    ) from exc

_ROLE_RANK = {UserRole.annotator: 1, UserRole.admin: 2, UserRole.owner: 3}
_JWKS_TTL = 600
_JWKS_FORCE_COOLDOWN = 30
_TOKEN_TTL = 300
_ROLE_PREFIX = "argilla_role:"
_WORKSPACE_PREFIX = "argilla_workspace:"


class _State:
    jwks = None
    jwks_at = 0.0
    jwks_forced_at = 0.0
    lock = asyncio.Lock()
    # sha256(keycloak token) -> (argilla token, cache expiry); LRU-bounded
    cache = OrderedDict()


async def _get_jwks(force: bool = False) -> dict:
    now = time.time()
    if not force and _State.jwks and now - _State.jwks_at < _JWKS_TTL:
        return _State.jwks
    async with _State.lock:
        if not force and _State.jwks and time.time() - _State.jwks_at < _JWKS_TTL:
            return _State.jwks
        # httpx default TLS context uses the system CA store, which honours
        # SSL_CERT_FILE/SSL_CERT_DIR (set from the PCAI root CA in the entrypoint).
        async with httpx.AsyncClient(timeout=10) as client:
            resp = await client.get(JWKS_URL)
            resp.raise_for_status()
            _State.jwks = resp.json()
            _State.jwks_at = time.time()
            log.info("loaded %d signing keys from %s", len(_State.jwks.get("keys", [])), JWKS_URL)
    return _State.jwks


def _audience_ok(claims: dict) -> bool:
    aud = claims.get("aud")
    if isinstance(aud, str):
        return aud == AUDIENCE
    if isinstance(aud, (list, tuple)):
        return AUDIENCE in aud
    return False


def _azp_ok(claims: dict) -> bool:
    azp = claims.get("azp")
    return isinstance(azp, str) and azp == CLIENT_ID


def _token_claims_ok(claims: dict) -> bool:
    """Reject anything that is not a user ID/access token for this deployment.

    The PCAI gateway injects the Keycloak ID token (typ "ID"); an access token
    (typ "Bearer") is accepted too. Service-account tokens are always rejected."""
    typ = claims.get("typ")
    if not isinstance(typ, str) or typ.lower() not in ("id", "bearer"):
        log.warning("rejected Keycloak token: typ=%r is not ID or Bearer", typ)
        return False
    if "clientId" in claims:
        log.warning("rejected Keycloak token: service-account token (clientId claim present)")
        return False
    preferred = claims.get("preferred_username")
    if isinstance(preferred, str) and preferred.startswith("service-account-"):
        log.warning("rejected Keycloak token: service-account token")
        return False
    sub = claims.get("sub")
    if not isinstance(sub, str) or not sub.strip():
        log.warning("rejected Keycloak token: missing sub claim")
        return False
    exp = claims.get("exp")
    if isinstance(exp, bool) or not isinstance(exp, (int, float)) or exp <= time.time():
        log.warning("rejected Keycloak token: missing or expired exp claim")
        return False
    return True


async def _verify_keycloak(token: str):
    try:
        header = jose_jwt.get_unverified_header(token)
    except JWTError:
        return None
    if not header.get("alg", "").startswith("RS") or not header.get("kid"):
        return None

    jwks = await _get_jwks()
    if header["kid"] not in {k.get("kid") for k in jwks.get("keys", [])}:
        # Unknown kid: refresh at most once per cooldown so a random kid cannot make
        # every request trigger an outbound JWKS fetch.
        now = time.time()
        if now - _State.jwks_forced_at < _JWKS_FORCE_COOLDOWN:
            log.warning("rejected Keycloak token: unknown kid %r (JWKS refresh cooldown)", header["kid"])
            return None
        _State.jwks_forced_at = now
        jwks = await _get_jwks(force=True)
    try:
        claims = jose_jwt.decode(
            token,
            jwks,
            algorithms=["RS256", "RS384", "RS512"],
            issuer=ISSUER,
            options={"verify_aud": False, "verify_at_hash": False},
        )
    except JWTError as e:
        log.warning("rejected Keycloak token: %s", e)
        return None
    if not _audience_ok(claims):
        log.warning("rejected Keycloak token: aud=%r does not contain configured audience", claims.get("aud"))
        return None
    if not _azp_ok(claims):
        log.warning("rejected Keycloak token: azp=%r does not equal configured client id", claims.get("azp"))
        return None
    if not _token_claims_ok(claims):
        return None
    return claims


def _roles_from_claims(claims: dict):
    """Return (role, workspaces, roles_present) from the configured client roles.

    Disabled unless PCAI_SSO_ALLOW_ROLE_SYNC=true. Realm roles are deliberately ignored:
    only roles on the configured client (resource_access[clientId].roles) with the
    argilla_role:/argilla_workspace: prefix are honoured. Workspace names are validated
    against ALLOWED_WORKSPACES by the caller. roles_present is False when the token has no
    roles list for the configured client at all (e.g. the gateway injects an ID token
    without a client-roles mapper); the caller then skips role/workspace reconciliation
    instead of demoting the user."""
    if not ALLOW_ROLE_SYNC or not CLIENT_ID:
        return None, [], False
    resource_access = claims.get("resource_access")
    client = resource_access.get(CLIENT_ID) if isinstance(resource_access, dict) else None
    roles = client.get("roles") if isinstance(client, dict) else None
    if not isinstance(roles, list):
        return None, [], False
    role = None
    workspaces = []
    for r in roles:
        if not isinstance(r, str):
            continue
        if r.startswith(_ROLE_PREFIX):
            try:
                candidate = UserRole(r[len(_ROLE_PREFIX):])
            except ValueError:
                continue
            if role is None or _ROLE_RANK[candidate] > _ROLE_RANK[role]:
                role = candidate
        elif r.startswith(_WORKSPACE_PREFIX):
            workspaces.append(r[len(_WORKSPACE_PREFIX):])
    return role, workspaces, True


def _sso_username(issuer: str, sub: str) -> str:
    """Deterministic Argilla username bound to (issuer, sub); never derived from a
    mutable username/email claim, so an existing local account cannot be adopted."""
    digest = hashlib.sha256((issuer + "\0" + sub).encode("utf-8")).hexdigest()[:16]
    return _SSO_USERNAME_PREFIX + digest


def _display_name(claims: dict, fallback: str) -> str:
    for claim in ("given_name", "name", USERNAME_CLAIM, "preferred_username", "email"):
        value = claims.get(claim)
        if isinstance(value, str) and value.strip():
            return value.strip()[:255]
    return fallback


async def _ensure_workspaces(db, names) -> None:
    for name in names:
        if await Workspace.get_by(db, name=name) is None:
            try:
                await accounts.create_workspace(db, {"name": name})
            except NotUniqueError:
                log.info("workspace %r was created concurrently; continuing", name)


async def _reconcile_workspaces(db, user, desired) -> bool:
    """Bring an SSO user workspace membership in line with desired (add and remove)."""
    changed = False
    desired_set = set(desired)
    current = {ws.name: ws for ws in (user.workspaces or [])}
    for name in desired:
        if name in current:
            continue
        ws = await Workspace.get_by(db, name=name)
        if ws is None:
            continue
        try:
            await accounts.create_workspace_user(db, {"workspace_id": ws.id, "user_id": user.id})
            changed = True
        except NotUniqueError:
            pass
    for name, ws in current.items():
        if name in desired_set:
            continue
        workspace_user = await WorkspaceUser.get_by(db, workspace_id=ws.id, user_id=user.id)
        if workspace_user is not None:
            await accounts.delete_workspace_user(db, workspace_user)
            changed = True
    return changed


async def _argilla_token_for(claims: dict):
    sub = claims.get("sub")
    if not isinstance(sub, str) or not sub.strip():
        return None
    sub = sub.strip()
    username = _sso_username(ISSUER, sub)
    if BUILTIN_OWNER_USERNAME and username == BUILTIN_OWNER_USERNAME:
        log.error("refusing to map SSO identity onto the built-in owner account")
        return None

    role, granted_workspaces, roles_present = _roles_from_claims(claims)
    unknown = [w for w in granted_workspaces if w not in ALLOWED_WORKSPACES]
    if unknown:
        log.warning(
            "ignoring workspace grant(s) not listed in PCAI_SSO_WORKSPACES: %s",
            ", ".join(sorted(set(unknown))),
        )
    workspaces = [w for w in granted_workspaces if w in ALLOWED_WORKSPACES] or ALLOWED_WORKSPACES

    first_name = _display_name(claims, sub)

    async with AsyncSessionLocal() as db:
        user = await accounts.get_user_by_username(db, username)
        just_created = False
        if user is None:
            await _ensure_workspaces(db, workspaces)
            try:
                user = await accounts.create_user_with_random_password(
                    db,
                    username=username,
                    first_name=first_name,
                    role=role or DEFAULT_ROLE,
                    workspaces=workspaces,
                )
                just_created = True
                log.info("created Argilla SSO user (role=%s, workspaces=%s)", user.role.value, workspaces)
            except NotUniqueError:
                # Concurrent first login: re-fetch the winner and continue.
                await db.rollback()
                user = await accounts.get_user_by_username(db, username)
                if user is None:
                    raise
            if user is None:
                return None
        if just_created:
            # The new user already has the desired role/workspaces; nothing to reconcile.
            return accounts.generate_user_token(user)

        changed = False
        if ALLOW_ROLE_SYNC and roles_present:
            target_role = role or DEFAULT_ROLE
            if user.role != target_role:
                user = await accounts.update_user(db, user=user, user_attrs={"role": target_role})
                changed = True
                if target_role in (UserRole.owner, UserRole.admin):
                    log.warning(
                        "synced privileged role of SSO user to %s from Keycloak client roles",
                        target_role.value,
                    )
                else:
                    log.info("synced role of SSO user to %s", target_role.value)
            if await _reconcile_workspaces(db, user, workspaces):
                changed = True
                log.info("reconciled SSO user workspace membership (%d workspace(s))", len(workspaces))
        else:
            if ALLOW_ROLE_SYNC:
                log.warning(
                    "allowRoleSync is enabled but the token has no resource_access.%s.roles claim; "
                    "skipping role/workspace sync for this login",
                    CLIENT_ID,
                )
            # Sync off (or no roles claim in the token): only make sure the SSO user can
            # reach the configured workspaces (add-only; extra grants stay Argilla-managed).
            existing_names = {ws.name for ws in (user.workspaces or [])}
            missing = [w for w in ALLOWED_WORKSPACES if w not in existing_names]
            if missing:
                await _ensure_workspaces(db, missing)
                if await _reconcile_workspaces(db, user, missing):
                    changed = True

        if changed:
            # Cached Argilla tokens embed the old role/workspace view; drop them so the
            # change is visible before the 300 s TTL expires.
            _State.cache.clear()
        return accounts.generate_user_token(user)


def _cache_get(key: str, now: float):
    hit = _State.cache.get(key)
    if hit is None:
        return None
    argilla_token, expiry = hit
    if expiry <= now:
        _State.cache.pop(key, None)
        return None
    _State.cache.move_to_end(key)
    return argilla_token


def _cache_put(key: str, argilla_token: str, expiry: float) -> None:
    _State.cache[key] = (argilla_token, expiry)
    _State.cache.move_to_end(key)
    while len(_State.cache) > CACHE_MAX:
        _State.cache.popitem(last=False)


async def _translate(token: str):
    try:
        JWT.decode(token)
        return None  # already a valid Argilla token
    except UnauthorizedError:
        pass

    cache_key = hashlib.sha256(token.encode("utf-8")).hexdigest()
    now = time.time()
    cached = _cache_get(cache_key, now)
    if cached:
        return cached

    claims = await _verify_keycloak(token)
    if claims is None:
        return None
    argilla_token = await _argilla_token_for(claims)
    if argilla_token:
        exp = claims.get("exp")
        try:
            exp = float(exp) if exp is not None else now + _TOKEN_TTL
        except (TypeError, ValueError):
            exp = now + _TOKEN_TTL
        expiry = min(now + _TOKEN_TTL, exp)
        if expiry > now:
            _cache_put(cache_key, argilla_token, expiry)
    return argilla_token


class PcaiSSOMiddleware:
    def __init__(self, app):
        self.app = app

    async def __call__(self, scope, receive, send):
        if scope["type"] == "http":
            headers = scope.get("headers") or []
            auth = next((v for k, v in headers if k == b"authorization"), None)
            if auth and auth[:7].lower() == b"bearer ":
                try:
                    new_token = await _translate(auth[7:].decode("latin-1").strip())
                except Exception:  # noqa: BLE001 - bridge must never take the request down
                    log.exception("SSO bridge error")
                    new_token = None
                if new_token:
                    scope = dict(scope)
                    scope["headers"] = [(k, v) for k, v in headers if k != b"authorization"] + [
                        (b"authorization", b"Bearer " + new_token.encode())
                    ]
        await self.app(scope, receive, send)


app = PcaiSSOMiddleware(argilla_app)
