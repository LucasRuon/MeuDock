#!/bin/sh
# Últimas execuções do Actions de um repositório, em JSON. Usa o gh já conectado (gh auth login).
# Preencha com dono/nome:
REPO=""

[ -n "$REPO" ] || { echo '{"error":"Preencha REPO em execucoes.sh."}'; exit 0; }
command -v gh >/dev/null || { echo '{"error":"Instale o GitHub CLI (brew install gh)."}'; exit 0; }
execucoes=$(gh run list -R "$REPO" -L 12 --json workflowName,displayTitle,status,conclusion,url,headBranch) ||
  { echo '{"error":"O gh não leu as execuções. Confira gh auth status."}'; exit 0; }
printf '{"repo":"%s","runs":%s}\n' "$REPO" "$execucoes"
