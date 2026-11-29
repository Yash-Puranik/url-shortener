#!/usr/bin/env bash

set -euo pipefail

NEW_IMAGE="$1"
COMPOSE_B64="$2"
ACR_NAME="$3"

APP_DIR="/opt/shortlink-service"
HEALTH_URL="http://localhost:8080/actuator/health" # needs Spring Boot Actuator
LAST_GOOD_FILE="$APP_DIR/last_good_image"

# run-command may start without HOME set; az and docker both store credentials there
export HOME="${HOME:-/root}"

mkdir -p "$APP_DIR"
cd "$APP_DIR"

# 1. Install the compose file the pipeline sent us
echo "$COMPOSE_B64" | base64 -d > compose.yml

# 2. Authenticate to ACR using the VM's managed identity (no stored password)
az login --identity --output none
az acr login --name "$ACR_NAME"

deploy() {
  echo "ACR_IMAGE=$1" > .env
  chmod 600 .env
  docker compose pull
  docker compose up -d --remove-orphans --no-build
}

wait_until_healthy() {
  for i in $(seq 1 30); do
    if curl -fsS "$HEALTH_URL" > /dev/null 2>&1; then
      return 0
    fi
    echo "Waiting for app to become healthy ($i/30)..."
    sleep 5
  done
  return 1
}

# 3. Deploy the new image and check it
echo "Deploying $NEW_IMAGE"
if deploy "$NEW_IMAGE" && wait_until_healthy; then
  echo "$NEW_IMAGE" > "$LAST_GOOD_FILE"
  docker image prune -f > /dev/null # removes only dangling layers
  echo "DEPLOY_RESULT=SUCCESS"
  exit 0
fi

# 4. Something failed: roll back to the last image that passed its health check
echo "Deployment failed or unhealthy"
if [ -f "$LAST_GOOD_FILE" ]; then
  PREVIOUS_IMAGE="$(cat "$LAST_GOOD_FILE")"
  echo "Rolling back to $PREVIOUS_IMAGE"
  deploy "$PREVIOUS_IMAGE" || true
  echo "DEPLOY_RESULT=ROLLED_BACK"
else
  echo "No previous good image exists (first deployment)"
  echo "DEPLOY_RESULT=FAILED"
fi
exit 1