#!/usr/bin/env bash
# One command to run the whole local playground:
#   anvil (local chain) + DeployLocal (two test tokens, MiniAMM pool with liquidity) + frontend on http://localhost:5174
# Stop everything with Ctrl+C.
set -e
cd "$(dirname "$0")"

RPC=http://127.0.0.1:8545
PORT=5174

for tool in anvil forge cast python3; do
  command -v "$tool" >/dev/null || { echo "Missing '$tool'. Install Foundry (foundryup) and python3 first."; exit 1; }
done

cleanup() {
  echo; echo "Stopping..."
  [ -n "$HTTP_PID" ] && kill "$HTTP_PID" 2>/dev/null || true
  [ -n "$ANVIL_PID" ] && kill "$ANVIL_PID" 2>/dev/null || true
}
trap cleanup EXIT INT TERM

echo "1/3 Starting anvil..."
anvil --silent > /tmp/amm-anvil.log 2>&1 &
ANVIL_PID=$!
for _ in $(seq 1 40); do
  cast block-number --rpc-url "$RPC" >/dev/null 2>&1 && break
  sleep 0.25
done
cast block-number --rpc-url "$RPC" >/dev/null 2>&1 || { echo "anvil did not start (is port 8545 busy?). Log: /tmp/amm-anvil.log"; exit 1; }

echo "2/3 Deploying TokenA + TokenB + MiniAMM and adding liquidity..."
forge script script/DeployLocal.s.sol --rpc-url "$RPC" --broadcast > /tmp/amm-deploy.log 2>&1 \
  || { echo "Deploy failed. Log: /tmp/amm-deploy.log"; tail -n 30 /tmp/amm-deploy.log; exit 1; }
POOL=$(grep -Eo 'MiniAMM +0x[0-9a-fA-F]{40}' /tmp/amm-deploy.log | grep -Eo '0x[0-9a-fA-F]{40}' | head -n1)
TOKEN=$(grep -Eo 'TokenA \(TKA\) +0x[0-9a-fA-F]{40}' /tmp/amm-deploy.log | grep -Eo '0x[0-9a-fA-F]{40}' | head -n1)

echo "3/3 Serving the frontend..."
(cd frontend && python3 -m http.server "$PORT" --bind 127.0.0.1 > /tmp/amm-http.log 2>&1) &
HTTP_PID=$!
sleep 0.5

URL="http://localhost:$PORT/?pool=$POOL"
echo
echo "  TokenA (TKA):    $TOKEN"
echo "  MiniAMM pool:    $POOL"
echo
echo "  Open in your browser:  $URL"
echo "  (Ctrl+C here stops everything)"
echo

# Try to open the Windows browser automatically when running inside WSL
if command -v cmd.exe >/dev/null 2>&1; then
  cmd.exe /c start "" "$URL" >/dev/null 2>&1 || true
elif command -v xdg-open >/dev/null 2>&1; then
  xdg-open "$URL" >/dev/null 2>&1 || true
fi

wait "$HTTP_PID"
