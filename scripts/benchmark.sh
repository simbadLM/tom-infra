#!/usr/bin/env bash
# =============================================================================
# benchmark.sh
# Tests post-déploiement de la stack TOM
# Produit benchmark-report.json (exit 0 = OK, exit 1 = KO)
# Usage : ./scripts/benchmark.sh
# =============================================================================
set -euo pipefail

# ─── Configuration ───────────────────────────────────────────────────────────
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPORT_FILE="${SCRIPT_DIR}/../benchmark-report.json"

SERVER_IP="${SERVER_IP:-localhost}"
VLLM_CHAT_URL="http://${SERVER_IP}:${VLLM_CHAT_PORT:-8000}"
VLLM_FIM_URL="http://${SERVER_IP}:${VLLM_FIM_PORT:-8001}"
QDRANT_URL="http://${SERVER_IP}:${QDRANT_PORT:-6333}"
TOM_RAG_URL="http://${SERVER_IP}:${TOM_RAG_PORT:-8080}"
VLLM_API_KEY="${VLLM_API_KEY:-tom-default-key}"

NUM_TTFT_REQUESTS=20
MAX_VRAM_MB=98304   # 96 GB
TTFT_P95_THRESHOLD=5.0
CONCURRENT_CHAT_REQUESTS=3

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
NC='\033[0m'

log_info()  { echo -e "${GREEN}[INFO]${NC}  $*"; }
log_warn()  { echo -e "${YELLOW}[WARN]${NC}  $*"; }
log_error() { echo -e "${RED}[ERROR]${NC} $*"; }

# ─── Initialisation du rapport ───────────────────────────────────────────────
TESTS=()
PASS=0
FAIL=0
TIMESTAMP=$(date -u +"%Y-%m-%dT%H:%M:%SZ")

add_result() {
    local name="$1" status="$2" detail="$3"
    TESTS+=("{\"name\":\"${name}\",\"status\":\"${status}\",\"detail\":\"${detail}\"}")
    if [[ "$status" == "pass" ]]; then ((PASS++)); else ((FAIL++)); fi
}

# ═══════════════════════════════════════════════════════════════════════════════
# TEST 1 : VRAM totale < 96 GB
# ═══════════════════════════════════════════════════════════════════════════════
log_info "Test 1/5 : Vérification VRAM..."
VRAM_USED=$(nvidia-smi --query-gpu=memory.used --format=csv,noheader,nounits 2>/dev/null | head -1 | tr -d ' ')
if [[ -z "$VRAM_USED" ]]; then
    add_result "vram_usage" "fail" "nvidia-smi indisponible"
    log_error "nvidia-smi indisponible"
elif [[ "$VRAM_USED" -lt "$MAX_VRAM_MB" ]]; then
    add_result "vram_usage" "pass" "${VRAM_USED}MB / ${MAX_VRAM_MB}MB"
    log_info "✅ VRAM : ${VRAM_USED} MB / ${MAX_VRAM_MB} MB"
else
    add_result "vram_usage" "fail" "${VRAM_USED}MB >= ${MAX_VRAM_MB}MB"
    log_error "❌ VRAM : ${VRAM_USED} MB ≥ ${MAX_VRAM_MB} MB"
fi

# ═══════════════════════════════════════════════════════════════════════════════
# TEST 2 : TTFT p95 < 5s (20 requêtes séquentielles)
# ═══════════════════════════════════════════════════════════════════════════════
log_info "Test 2/5 : Mesure TTFT (${NUM_TTFT_REQUESTS} requêtes)..."
TTFT_VALUES=()

for i in $(seq 1 $NUM_TTFT_REQUESTS); do
    START_TIME=$(date +%s%N)

    RESPONSE=$(curl -s -w "\n%{time_starttransfer}" -o /dev/null \
        -X POST "${VLLM_CHAT_URL}/v1/chat/completions" \
        -H "Content-Type: application/json" \
        -H "Authorization: Bearer ${VLLM_API_KEY}" \
        -d "{
            \"model\": \"devstral-small-2\",
            \"messages\": [{\"role\":\"user\",\"content\":\"Écris une fonction C++ qui calcule la factorielle de n. Requête benchmark #${i}\"}],
            \"max_tokens\": 64,
            \"stream\": false
        }" 2>/dev/null)

    TTFT=$(echo "$RESPONSE" | tail -1)
    if [[ -n "$TTFT" && "$TTFT" =~ ^[0-9]+\.[0-9]+$ ]]; then
        TTFT_VALUES+=("$TTFT")
        printf "  Requête %2d/%d : TTFT = %.3fs\n" "$i" "$NUM_TTFT_REQUESTS" "$TTFT"
    else
        log_warn "  Requête ${i} : échec"
    fi
done

# Calcul p95
if [[ ${#TTFT_VALUES[@]} -gt 0 ]]; then
    SORTED_TTFT=$(printf '%s\n' "${TTFT_VALUES[@]}" | sort -n)
    P95_INDEX=$(echo "${#TTFT_VALUES[@]} * 95 / 100" | bc)
    [[ "$P95_INDEX" -lt 1 ]] && P95_INDEX=1
    TTFT_P95=$(echo "$SORTED_TTFT" | sed -n "${P95_INDEX}p")

    log_info "TTFT p95 = ${TTFT_P95}s (seuil : ${TTFT_P95_THRESHOLD}s)"

    PASS_TTFT=$(echo "$TTFT_P95 < $TTFT_P95_THRESHOLD" | bc -l)
    if [[ "$PASS_TTFT" -eq 1 ]]; then
        add_result "ttft_p95" "pass" "${TTFT_P95}s < ${TTFT_P95_THRESHOLD}s"
        log_info "✅ TTFT p95 OK"
    else
        add_result "ttft_p95" "fail" "${TTFT_P95}s >= ${TTFT_P95_THRESHOLD}s"
        log_error "❌ TTFT p95 trop élevé"
    fi
else
    add_result "ttft_p95" "fail" "Aucune requête réussie"
    log_error "❌ Aucune requête TTFT réussie"
fi

# ═══════════════════════════════════════════════════════════════════════════════
# TEST 3 : 3 requêtes Chat concurrentes sans erreur
# ═══════════════════════════════════════════════════════════════════════════════
log_info "Test 3/5 : ${CONCURRENT_CHAT_REQUESTS} requêtes Chat concurrentes..."
PIDS=()
RESULTS_DIR=$(mktemp -d)

for i in $(seq 1 $CONCURRENT_CHAT_REQUESTS); do
    (
        HTTP_CODE=$(curl -s -o "${RESULTS_DIR}/response_${i}.json" -w "%{http_code}" \
            -X POST "${VLLM_CHAT_URL}/v1/chat/completions" \
            -H "Content-Type: application/json" \
            -H "Authorization: Bearer ${VLLM_API_KEY}" \
            -d "{
                \"model\": \"devstral-small-2\",
                \"messages\": [{\"role\":\"user\",\"content\":\"Explique le pattern RAII en C++. Requête concurrente #${i}\"}],
                \"max_tokens\": 128,
                \"stream\": false
            }" 2>/dev/null)
        echo "$HTTP_CODE" > "${RESULTS_DIR}/status_${i}.txt"
    ) &
    PIDS+=($!)
done

# Attendre toutes les requêtes
CONCURRENT_ERRORS=0
for pid in "${PIDS[@]}"; do
    wait "$pid" || ((CONCURRENT_ERRORS++))
done

# Vérifier les codes HTTP
for i in $(seq 1 $CONCURRENT_CHAT_REQUESTS); do
    STATUS=$(cat "${RESULTS_DIR}/status_${i}.txt" 2>/dev/null || echo "000")
    if [[ "$STATUS" != "200" ]]; then
        ((CONCURRENT_ERRORS++))
        log_warn "  Requête concurrente ${i} : HTTP ${STATUS}"
    fi
done

rm -rf "$RESULTS_DIR"

if [[ $CONCURRENT_ERRORS -eq 0 ]]; then
    add_result "concurrent_chat" "pass" "${CONCURRENT_CHAT_REQUESTS} requêtes OK"
    log_info "✅ Requêtes concurrentes OK"
else
    add_result "concurrent_chat" "fail" "${CONCURRENT_ERRORS} erreurs sur ${CONCURRENT_CHAT_REQUESTS}"
    log_error "❌ ${CONCURRENT_ERRORS} erreurs concurrentes"
fi

# ═══════════════════════════════════════════════════════════════════════════════
# TEST 4 : Qdrant /health
# ═══════════════════════════════════════════════════════════════════════════════
log_info "Test 4/5 : Qdrant health..."
QDRANT_STATUS=$(curl -s -o /dev/null -w "%{http_code}" "${QDRANT_URL}/healthz" 2>/dev/null)
if [[ "$QDRANT_STATUS" == "200" ]]; then
    add_result "qdrant_health" "pass" "HTTP ${QDRANT_STATUS}"
    log_info "✅ Qdrant OK"
else
    add_result "qdrant_health" "fail" "HTTP ${QDRANT_STATUS}"
    log_error "❌ Qdrant KO (HTTP ${QDRANT_STATUS})"
fi

# ═══════════════════════════════════════════════════════════════════════════════
# TEST 5 : tom-rag /health
# ═══════════════════════════════════════════════════════════════════════════════
log_info "Test 5/5 : tom-rag health..."
RAG_STATUS=$(curl -s -o /dev/null -w "%{http_code}" "${TOM_RAG_URL}/health" 2>/dev/null)
if [[ "$RAG_STATUS" == "200" ]]; then
    add_result "tom_rag_health" "pass" "HTTP ${RAG_STATUS}"
    log_info "✅ tom-rag OK"
else
    add_result "tom_rag_health" "fail" "HTTP ${RAG_STATUS}"
    log_error "❌ tom-rag KO (HTTP ${RAG_STATUS})"
fi

# ═══════════════════════════════════════════════════════════════════════════════
# Génération du rapport JSON
# ═══════════════════════════════════════════════════════════════════════════════
TESTS_JSON=$(printf '%s,' "${TESTS[@]}")
TESTS_JSON="[${TESTS_JSON%,}]"

OVERALL="go"
[[ $FAIL -gt 0 ]] && OVERALL="nogo"

cat > "$REPORT_FILE" <<EOF
{
  "timestamp": "${TIMESTAMP}",
  "overall": "${OVERALL}",
  "summary": {
    "total": $((PASS + FAIL)),
    "pass": ${PASS},
    "fail": ${FAIL}
  },
  "tests": ${TESTS_JSON}
}
EOF

echo ""
echo "================================================================="
if [[ "$OVERALL" == "go" ]]; then
    log_info "🟢 RÉSULTAT : GO — ${PASS}/${PASS} tests passés"
else
    log_error "🔴 RÉSULTAT : NOGO — ${FAIL} test(s) en échec"
fi
echo "Rapport : ${REPORT_FILE}"
echo "================================================================="

cat "$REPORT_FILE" | python3 -m json.tool 2>/dev/null || cat "$REPORT_FILE"

[[ "$OVERALL" == "go" ]] && exit 0 || exit 1
