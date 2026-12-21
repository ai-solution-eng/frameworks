"""PCAI Keycloak pluggable auth service for Langflow 1.14.1.

Registered at runtime via lfx.toml:

    [services]
    auth_service = "pcai_keycloak.auth:KeycloakAuthService"

No custom Docker image is required. This module is mounted onto PYTHONPATH from
a ConfigMap and discovered by lfx's ServiceManager (config-file discovery path),
which registers it as the `auth_service`, overriding the built-in JWT factory.

Topology (PCAI / EzUA):
    The Istio gateway runs oauth2-proxy via a CUSTOM AuthorizationPolicy. The
    proxy performs the interactive Keycloak OIDC redirect/callback and forwards
    the user's Keycloak **ID token** as `Authorization: Bearer <jwt>` — the
    gateway's alpha config injects `Authorization` from claim `id_token` with
    prefix `Bearer ` (the same envelope used by the other ua-fronted apps).
    Langflow's stock `oauth2_login` security scheme reads that bearer token (or
    the `access_token_lf` cookie of a local login); this plugin never reads
    `X-Forwarded-User` / `X-Forwarded-Email` / `X-Forwarded-Access-Token` headers.
    A Keycloak ID token carries `aud=azp=ua` (the oauth2-proxy clientID),
    `typ: ID` in the payload, and `preferred_username`/`email` plus `groups`
    only when the realm emits a group mapper; `realm_access`/`resource_access`
    are generally absent.
    Langflow itself therefore needs no login-redirect routes; it only validates
    the forwarded token and maps it to a local user.

Split-horizon OIDC:
    OIDC_ISSUER   -> external HTTPS issuer URL, verified against the `iss` claim.
    OIDC_JWKS_URL -> in-cluster certs endpoint used to fetch signing keys
                     (plain http is accepted only for cluster-local hosts).
    OIDC_AUDIENCE -> REQUIRED expected audience (comma-separated list allowed).
                     Matches the token's `azp` when present, otherwise `aud`
                     (PCAI convention: `ua`, the platform oauth2-proxy client).

Security invariants:
  * Fail closed on configuration: OIDC_ISSUER, OIDC_JWKS_URL and OIDC_AUDIENCE
    are mandatory; the service refuses to start without them, so audience
    verification can never be silently disabled.
  * The JWT is always signed-token verified (asymmetric algorithms only; no
    `none`/HMAC confusion) and the JOSE header `typ` must be PRESENT and in the
    RFC 9068 access-token allowlist used by the other PCAI ua-fronted apps
    (`JWT`, `at+jwt`, `application/jwt`, `application/at+jwt`). The payload
    `typ=ID` of the forwarded Keycloak ID token is not constrained (only the
    header is checked).
  * SSO identity is bound ONLY by (provider, sub) through the unique
    sso_user_profile indexes. A token never links to an existing local account
    by username or email, and an existing profile is never re-bound.
  * A first-time JIT user is created inactive (pending admin activation) unless
    an explicit policy authorises activation: OIDC_JIT_AUTO_ACTIVATE=true and
    either a matching group in OIDC_JIT_ALLOWED_GROUPS or (when no group list is
    configured — announced by a startup WARNING) `email_verified=true`.
  * JWKS keys are cached by one PyJWKClient with a bounded key count and TTL;
    no token cache is kept.
  * Only credential verdicts (PyJWT errors) become 401s. JWKS/backend failures
    raise AuthBackendUnavailableError (503); database errors are never
    translated into "invalid token".
"""

from __future__ import annotations

import hashlib
import os
import secrets
from datetime import datetime, timezone
from typing import Any
from urllib.parse import urlparse

import jwt
from fastapi import HTTPException
from jwt import PyJWKClient
from jwt.exceptions import PyJWKClientConnectionError, PyJWKClientError, PyJWTError
from langflow.initial_setup.setup import get_or_create_default_folder
from langflow.services.auth.exceptions import (
    AuthBackendUnavailableError,
    InactiveUserError,
    InvalidTokenError,
    TokenExpiredError,
)
from langflow.services.auth.service import AuthService
from langflow.services.auth.user_admission import admit_user_creation
from langflow.services.creation_hooks import (
    PreCreationDenied,
    pre_creation_denied_to_http,
)
from langflow.services.database.models import SSOUserProfile
from langflow.services.database.models.user.crud import (
    get_user_by_id,
    get_user_by_username_case_insensitive,
    update_user_last_login_at,
)
from langflow.services.database.models.user.model import User
from langflow.services.deps import get_authorization_service, get_variable_service
from lfx.log.logger import logger
from sqlalchemy.exc import IntegrityError
from sqlmodel import select

# Asymmetric signature algorithms only: `none` and HS* must never be accepted
# (a JWKS public key would otherwise be usable as an HMAC secret).
_ALLOWED_ALGORITHMS = frozenset(
    {"RS256", "RS384", "RS512", "PS256", "PS384", "PS512", "ES256", "ES384", "ES512"}
)
# RFC 9068 token-type allowlist (PCAI P2-2 convention): the JOSE header `typ`
# must be PRESENT and one of JWT / at+jwt / application/jwt / application/at+jwt.
# An absent `typ` or any other value is refused before signature work. Keycloak
# ID tokens send header typ="JWT"; their payload `typ="ID"` is accepted because
# only the header is checked.
_ALLOWED_TOKEN_TYPES = frozenset(
    {"jwt", "at+jwt", "application/jwt", "application/at+jwt"}
)
# Bounds for the single JWKS client: keys rotate, attacker-supplied kids cannot
# grow the cache without limit, and the IdP is not hammered per request.
_JWKS_CACHE_TTL_SECONDS = 300
_JWKS_MAX_CACHED_KEYS = 16
_JWKS_TIMEOUT_SECONDS = 10
# Cluster-local suffixes allowed to use plain http for the JWKS fetch.
_CLUSTER_LOCAL_SUFFIXES = (".svc.cluster.local", ".svc")
_LOOPBACK_HOSTS = frozenset({"localhost", "127.0.0.1", "::1"})


def _env(name: str, default: str | None = None) -> str | None:
    val = os.getenv(name, default)
    return val.strip() if isinstance(val, str) else val


def _env_list(name: str) -> list[str]:
    raw = _env(name)
    if not raw:
        return []
    return [item.strip() for item in raw.split(",") if item.strip()]


def _env_bool(name: str, default: bool = False) -> bool:
    raw = _env(name)
    if not raw:
        return default
    return raw.lower() in {"1", "true", "yes", "on"}


def _env_int(name: str, default: int) -> int:
    raw = _env(name)
    if not raw:
        return default
    try:
        return int(raw)
    except ValueError as exc:
        msg = f"{name} must be an integer, got {raw!r}"
        raise RuntimeError(msg) from exc


def _is_cluster_local_host(host: str | None) -> bool:
    if not host:
        return False
    host = host.lower().rstrip(".")
    return host in _LOOPBACK_HOSTS or host.endswith(_CLUSTER_LOCAL_SUFFIXES)


def _typ_allowed(typ: object) -> bool:
    """RFC 9068 JOSE-header token-type check: `typ` must be PRESENT and allowlisted."""
    if not isinstance(typ, str):
        return False
    value = typ.strip().split(";", 1)[0].strip().lower()
    return value in _ALLOWED_TOKEN_TYPES


def _audience_matches(claims: dict[str, Any], audiences: list[str]) -> bool:
    """PCAI audience rule: `azp` when present, otherwise `aud`.

    Mirrors the ua-fronted apps in this fleet. The gateway forwards the
    oauth2-proxy ID token, whose `aud` and `azp` are the clientID (`ua`); a
    Keycloak access token would carry `aud="account"` with `azp=<client>`.
    `azp`, when present, is the reliable client binding, so it is authoritative.
    """
    azp = claims.get("azp")
    if isinstance(azp, str) and azp.strip():
        return azp.strip() in audiences
    aud = claims.get("aud")
    if isinstance(aud, str):
        return aud in audiences
    if isinstance(aud, list):
        return any(isinstance(item, str) and item in audiences for item in aud)
    return False


def _claim_values(claims: dict[str, Any], claim_path: str) -> list[str]:
    """Read a string or list-of-strings claim, supporting dotted paths."""
    node: Any = claims
    for part in claim_path.split("."):
        if not isinstance(node, dict):
            return []
        node = node.get(part)
    if isinstance(node, str):
        return [node]
    if isinstance(node, (list, tuple, set)):
        return [item for item in node if isinstance(item, str)]
    return []


def _fallback_username(provider: str, subject: str) -> str:
    digest = hashlib.sha256(f"{provider}:{subject}".encode()).hexdigest()[:12]
    return f"{provider[:200] or 'external'}-{digest}"


class KeycloakAuthService(AuthService):
    """Subclasses the stock JWT AuthService.

    Inherits the complete ``BaseAuthService`` surface (API keys, token issuance,
    refresh sessions, superuser creation, MCP auth, encryption, authz hooks).
    Only token verification is extended so that:
      * locally-issued Langflow JWTs still work (superuser / API-key flows), and
      * Keycloak-issued OIDC access tokens are accepted and mapped to a local user.
    """

    def __init__(self, settings_service) -> None:
        super().__init__(settings_service)
        self.provider = _env("OIDC_PROVIDER_NAME") or "keycloak"
        self.issuer = (_env("OIDC_ISSUER") or "").rstrip("/")
        self.jwks_url = _env("OIDC_JWKS_URL") or ""
        self.audiences = _env_list("OIDC_AUDIENCE")
        self.algorithms = [alg.upper() for alg in _env_list("OIDC_ALGORITHMS")] or [
            "RS256"
        ]
        self.clock_skew_seconds = _env_int("OIDC_CLOCK_SKEW_SECONDS", 60)
        self.username_claim = _env("OIDC_USERNAME_CLAIM") or "preferred_username"
        self.email_claim = _env("OIDC_EMAIL_CLAIM") or "email"
        self.groups_claim = _env("OIDC_JIT_GROUPS_CLAIM") or "groups"
        self.jit_auto_activate = _env_bool("OIDC_JIT_AUTO_ACTIVATE", False)
        self.jit_allowed_groups = set(_env_list("OIDC_JIT_ALLOWED_GROUPS"))
        self._validate_config()
        self._jwks_client = PyJWKClient(
            self.jwks_url,
            cache_keys=True,
            max_cached_keys=_JWKS_MAX_CACHED_KEYS,
            lifespan=_JWKS_CACHE_TTL_SECONDS,
            timeout=_JWKS_TIMEOUT_SECONDS,
        )
        logger.info(
            f"KeycloakAuthService active (provider={self.provider}, "
            f"issuer={self.issuer}, jwks={self.jwks_url}, "
            f"audiences={','.join(self.audiences)}, "
            f"jit_auto_activate={self.jit_auto_activate}, "
            f"jit_allowed_groups={len(self.jit_allowed_groups)})"
        )
        if self.jit_auto_activate and not self.jit_allowed_groups:
            logger.warning(
                "OIDC_JIT_AUTO_ACTIVATE=true with no OIDC_JIT_ALLOWED_GROUPS: "
                "first-time SSO users will auto-activate whenever the token carries "
                "email_verified=true alone. Set OIDC_JIT_ALLOWED_GROUPS (or "
                "jit.autoActivate=false) for group-authorized activation."
            )

    def _validate_config(self) -> None:
        """Refuse to start with an incomplete SSO configuration (fail closed)."""
        missing = [
            name
            for name, present in (
                ("OIDC_ISSUER", bool(self.issuer)),
                ("OIDC_JWKS_URL", bool(self.jwks_url)),
                ("OIDC_AUDIENCE", bool(self.audiences)),
            )
            if not present
        ]
        if missing:
            msg = (
                "KeycloakAuthService misconfigured: missing "
                + ", ".join(missing)
                + ". "
                "Refusing to start with an unverified issuer/audience; SSO must not "
                "silently fall back to accepting tokens without them."
            )
            raise RuntimeError(msg)
        if not self.issuer.startswith("https://"):
            msg = "KeycloakAuthService misconfigured: OIDC_ISSUER must be an https URL."
            raise RuntimeError(msg)
        parsed = urlparse(self.jwks_url)
        if parsed.scheme == "https":
            pass
        elif parsed.scheme == "http" and _is_cluster_local_host(parsed.hostname):
            # Split-horizon in-cluster fetch: the cluster network is the trust
            # boundary, the token `iss` is compared against the public https URL.
            pass
        else:
            msg = (
                "KeycloakAuthService misconfigured: OIDC_JWKS_URL must use https "
                "(plain http is accepted only for cluster-local *.svc / *.svc.cluster.local "
                "and loopback hosts)."
            )
            raise RuntimeError(msg)
        unsupported = sorted(set(self.algorithms) - _ALLOWED_ALGORITHMS)
        if unsupported:
            msg = (
                "KeycloakAuthService misconfigured: OIDC_ALGORITHMS may only contain "
                f"asymmetric JWT algorithms, got {unsupported}."
            )
            raise RuntimeError(msg)

    # ------------------------------------------------------------------ #
    # Token verification                                                 #
    # ------------------------------------------------------------------ #
    async def _authenticate_with_token(self, token: str, db) -> User:
        # 1) Stock path first: locally-issued Langflow access tokens
        #    (superuser login, refresh tokens, internal calls).
        try:
            return await super()._authenticate_with_token(token, db)
        except (InvalidTokenError, TokenExpiredError):
            # "Not one of ours" — try it as a Keycloak OIDC token below.
            # InactiveUserError / InvalidCredentialsError / AuthBackendUnavailableError
            # mean the native path recognised the token or hit a backend failure;
            # they must propagate instead of being retried as OIDC.
            pass

        # 2) Validate as a Keycloak OIDC access token. Only credential verdicts
        #    become InvalidTokenError/TokenExpiredError; backend failures raise
        #    AuthBackendUnavailableError (503) and unexpected errors propagate.
        claims = await self._verify_oidc_token(token)
        user = await self.get_or_create_user_from_claims(claims, db)
        if not user.is_active:
            msg = "User account is inactive"
            raise InactiveUserError(msg)
        return user

    async def _verify_oidc_token(self, token: str) -> dict[str, Any]:
        try:
            header = jwt.get_unverified_header(token)
        except PyJWTError as exc:
            msg = "Invalid OIDC token"
            raise InvalidTokenError(msg) from exc
        # RFC 9068 checks only the JWT HEADER `typ`, which must be PRESENT and
        # allowlisted (JWT / at+jwt / application/*). Keycloak ID tokens send
        # header typ="JWT" and payload typ="ID"; the payload typ is deliberately
        # not constrained or required to be "Bearer" (the gateway forwards the
        # ID token).
        if not _typ_allowed(header.get("typ")):
            logger.warning("OIDC token rejected: disallowed token type")
            msg = "Invalid OIDC token"
            raise InvalidTokenError(msg)

        try:
            signing_key = self._jwks_client.get_signing_key_from_jwt(token)
        except PyJWKClientConnectionError as exc:
            # The IdP (or the in-cluster route to it) is down: a credential was
            # never judged, so report 503 instead of blaming the token.
            logger.error(f"OIDC JWKS endpoint unavailable: {exc}")
            msg = "OIDC signing keys are unavailable"
            raise AuthBackendUnavailableError(msg) from exc
        except PyJWKClientError as exc:
            logger.warning(f"OIDC signing key lookup failed: {exc}")
            msg = "Invalid OIDC token"
            raise InvalidTokenError(msg) from exc

        try:
            claims = jwt.decode(
                token,
                signing_key.key,
                algorithms=self.algorithms,
                issuer=self.issuer,
                options={
                    "verify_signature": True,
                    "verify_exp": True,
                    "verify_nbf": True,
                    "verify_iat": True,
                    "verify_iss": True,
                    # Audience is verified by _audience_matches() below, which
                    # follows the PCAI azp-first rule instead of aud-only.
                    # (An ID token's aud is the oauth2-proxy client id `ua`.)
                    "verify_aud": False,
                    "require": ["exp", "iss", "sub"],
                    "leeway": self.clock_skew_seconds,
                },
            )
        except jwt.ExpiredSignatureError as exc:
            msg = "OIDC token expired"
            raise TokenExpiredError(msg) from exc
        except PyJWTError as exc:
            logger.warning(f"OIDC token rejected: {type(exc).__name__}")
            msg = "Invalid OIDC token"
            raise InvalidTokenError(msg) from exc

        if not _audience_matches(claims, self.audiences):
            logger.warning("OIDC token rejected: audience does not match OIDC_AUDIENCE")
            msg = "Invalid OIDC token"
            raise InvalidTokenError(msg)
        return claims

    # ------------------------------------------------------------------ #
    # Identity mapping + JIT provisioning                                #
    # ------------------------------------------------------------------ #
    def extract_user_info_from_claims(self, claims: dict) -> dict:
        sub = claims.get("sub")
        if not isinstance(sub, str) or not sub.strip():
            msg = "OIDC token missing 'sub' claim"
            raise InvalidTokenError(msg)
        sub = sub.strip()

        raw_email = claims.get(self.email_claim)
        email = (
            raw_email.strip()[:320]
            if isinstance(raw_email, str) and raw_email.strip()
            else None
        )

        # A present-but-unusable username claim rejects the token (PCAI P2-2);
        # the fallback chain only covers an ABSENT claim.
        raw_username = claims.get(self.username_claim)
        if raw_username is not None:
            if not isinstance(raw_username, str):
                msg = "OIDC token has an invalid username claim"
                raise InvalidTokenError(msg)
            username = "".join(ch for ch in raw_username.strip() if ch.isprintable())[
                :255
            ]
            if not username:
                msg = "OIDC token has an invalid username claim"
                raise InvalidTokenError(msg)
        else:
            username = email or _fallback_username(self.provider, sub)

        return {
            "provider": self.provider,
            "sub": sub,
            "email": email,
            "username": username,
        }

    def _jit_is_authorized(self, claims: dict) -> bool:
        """Decide whether a first-time SSO user may be created ACTIVE.

        Default is False: the user is created pending an administrator.
        Auto-activation requires both the explicit operator opt-in and a
        positive authorization signal — membership of a configured group, or
        (when no group list is configured) a verified email claim.

        PCAI forwards the ID token, which has no `realm_access` /
        `resource_access` claims and carries `groups` only when the realm has a
        group mapper. An absent groups claim is treated as "no match": with
        ``allowedGroups`` configured the user stays pending (fail closed); it
        never crashes or falls back to another authorization signal.

        With ``allowedGroups`` empty, auto-activation trusts the token's
        ``email_verified=true`` claim alone; startup logs a WARNING for that
        configuration (see ``__init__``).
        """
        if not self.jit_auto_activate:
            return False
        if self.jit_allowed_groups:
            groups = set(_claim_values(claims, self.groups_claim))
            return bool(groups & self.jit_allowed_groups)
        return claims.get("email_verified") is True

    async def _unique_username(self, db, info: dict) -> str:
        """Pick a username that cannot collide with an existing local account.

        Collisions are resolved with an opaque fallback; an existing local user
        with the same name is NEVER linked to or replaced by the SSO identity.
        """
        desired = info["username"]
        if await get_user_by_username_case_insensitive(db, desired) is None:
            return desired
        fallback = _fallback_username(info["provider"], info["sub"])
        if await get_user_by_username_case_insensitive(db, fallback) is None:
            return fallback
        digest = hashlib.sha256(
            f"{info['provider']}:{info['sub']}:{desired}".encode()
        ).hexdigest()[:16]
        return f"{info['provider'][:200] or 'external'}-{digest}"

    async def _refresh_mapped_user(
        self, profile: SSOUserProfile, info: dict, now: datetime, db
    ) -> User:
        user = await get_user_by_id(db, profile.user_id)
        if user is None:
            msg = "Mapped external user was not found"
            raise InvalidTokenError(msg)
        if not user.is_active:
            msg = "User account is inactive"
            raise InactiveUserError(msg)
        # Keep the existing binding untouched; only refresh display email + activity.
        if info["email"] is not None:
            profile.email = info["email"]
        profile.sso_last_login_at = now
        profile.updated_at = now
        db.add(profile)
        await update_user_last_login_at(user.id, db)
        return user

    async def get_or_create_user_from_claims(self, claims: dict, db) -> User:
        info = self.extract_user_info_from_claims(claims)
        now = datetime.now(timezone.utc)
        profile_stmt = select(SSOUserProfile).where(
            SSOUserProfile.sso_provider == info["provider"],
            SSOUserProfile.sso_user_id == info["sub"],
        )

        # a) Existing (provider, sub) binding -> the mapped user, nothing else.
        #    SQLModel AsyncSession.exec is a query method (not builtin eval/exec).
        profile = (await db.exec(profile_stmt)).first()
        if profile is not None:
            return await self._refresh_mapped_user(profile, info, now, db)

        # b) No binding: never match an existing local user by username/email
        #    (that would be an account-takeover path). Create a fresh user with
        #    a username that cannot collide, and bind it to (provider, sub) only.
        username = await self._unique_username(db, info)
        is_active = self._jit_is_authorized(claims)
        user = User(
            username=username,
            password=self.get_password_hash(secrets.token_urlsafe(48)),
            is_active=is_active,
            is_superuser=False,
            last_login_at=now,
        )
        try:
            # 1.14.1 authorization hook: registered policy may refuse user creation.
            await admit_user_creation(
                db,
                authorization_service=get_authorization_service(),
                candidate=user,
            )
            db.add(user)
            # Flush the user before its profile: SSOUserProfile.user_id is a bare FK.
            await db.flush()
            new_profile = SSOUserProfile(
                user_id=user.id,
                sso_provider=info["provider"],
                sso_user_id=info["sub"],
                email=info["email"],
                sso_last_login_at=now,
            )
            db.add(new_profile)
            await db.flush()
            await get_or_create_default_folder(db, user.id)
            await get_variable_service().initialize_user_variables(user.id, db)
            await db.refresh(user)
        except HTTPException:
            await db.rollback()
            raise
        except PreCreationDenied as denied:
            await db.rollback()
            raise pre_creation_denied_to_http(denied) from denied
        except IntegrityError:
            # Lost a creation race: the unique (provider, sub) index decided.
            await db.rollback()
            profile = (await db.exec(profile_stmt)).first()
            if profile is None:
                raise
            return await self._refresh_mapped_user(profile, info, now, db)

        if is_active:
            logger.info(
                f"JIT-provisioned active SSO user '{username}' "
                f"(provider={info['provider']}, sub={info['sub']})"
            )
        else:
            logger.info(
                f"JIT-provisioned SSO user '{username}' as INACTIVE (pending admin "
                f"activation; provider={info['provider']}, sub={info['sub']})"
            )
        return user


# No monkey-patching: Langflow 1.14.1 ships oauth2_login, _get_external_token and
# database-backed JWT verification; this class only extends token verification.
