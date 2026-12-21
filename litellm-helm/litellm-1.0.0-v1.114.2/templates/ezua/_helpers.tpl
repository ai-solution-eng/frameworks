{{/*
PCAI platform routing tables for the VirtualService. Keep in sync with the path lists in
templates/ingress.yaml (which mirrors litellm/runtime/gateway/routes/allowlist.py).
*/}}
{{- define "litellm.ezua.uiPaths" -}}
{{- toYaml (list
    (dict "path" "/favicon.ico" "pathType" "Exact")
    (dict "path" "/litellm-asset-prefix" "pathType" "Prefix")
    (dict "path" "/_next" "pathType" "Prefix")
    (dict "path" "/ui" "pathType" "Prefix")) -}}
{{- end -}}

{{- define "litellm.ezua.gatewayExactPaths" -}}
{{- toYaml (list "/test" "/debug/memory/summary" "/eu_jev/v1/systemone") -}}
{{- end -}}

{{- define "litellm.ezua.gatewayPrefixGroups" -}}
{{- toYaml (list
    (list "/chat" "/v1/chat") (list "/completions" "/v1/completions") (list "/embeddings" "/v1/embeddings")
    (list "/moderations" "/v1/moderations") (list "/audio" "/v1/audio") (list "/images" "/v1/images")
    (list "/files" "/v1/files") (list "/batches" "/v1/batches") (list "/fine_tuning" "/v1/fine_tuning")
    (list "/fine-tuning" "/v1/fine-tuning") (list "/responses" "/v1/responses") (list "/threads" "/v1/threads")
    (list "/assistants" "/v1/assistants") (list "/vector_stores" "/v1/vector_stores") (list "/models" "/v1/models")
    (list "/messages" "/v1/messages") (list "/a2a" "/v1/a2a") (list "/rerank" "/v1/rerank")
    (list "/decisions" "/v1/decisions") (list "/systemone" "/v1/systemone") (list "/extraction" "/v1/extraction")
    (list "/ocr" "/v1/ocr") (list "/rag" "/v1/rag") (list "/video" "/v1/video")
    (list "/videos" "/v1/videos") (list "/search" "/v1/search") (list "/containers" "/v1/containers")
    (list "/realtime" "/v1/realtime") (list "/live/sessions" "/v1/live/sessions") (list "/v1/skills" "/v1/indexes")
    (list "/v1/evals" "/v2/rerank") (list "/v1beta" "/v1/memory") (list "/openai" "/engines")
    (list "/queue/chat" "/api/event_logging") (list "/toolset" "/interactions") (list "/azure" "/anthropic")
    (list "/azure_ai" "/azure_speech") (list "/aws" "/bedrock") (list "/transcribe" "/comprehendmedical")
    (list "/cohere" "/gemini") (list "/google" "/gigachat") (list "/vertex_ai" "/vertex-ai")
    (list "/assemblyai" "/eu.assemblyai") (list "/fal_ai" "/deepgram") (list "/vllm" "/langfuse")
    (list "/mistral" "/openrouter") (list "/nvidia_nim") (list "/groq" "/voyage")
    (list "/cursor" "/milvus") (list "/tinyfish" "/openai_passthrough") (list "/watsonx")
    (list "/health" "/metrics")) -}}
{{- end -}}
