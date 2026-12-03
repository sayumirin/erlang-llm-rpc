#!/bin/sh
# Start the local Jenkins on http://localhost:8080 and run the pipeline once.
# Usage: jenkins/run.sh <git URL of this repository>
set -eu
REPO_URL=${1:?usage: jenkins/run.sh <git URL>}
cd "$(dirname "$0")"

docker build -t erlang-llm-rpc-jenkins .
docker rm -f erlang-llm-rpc-jenkins >/dev/null 2>&1 || true
docker run -d --name erlang-llm-rpc-jenkins -p 8080:8080 \
    -e REPO_URL="$REPO_URL" \
    -v /var/run/docker.sock:/var/run/docker.sock \
    erlang-llm-rpc-jenkins

echo "Waiting for Jenkins..."
until curl -sf http://localhost:8080/job/erlang-llm-rpc/api/json >/dev/null; do sleep 3; done

# Jenkins wants a CSRF crumb, tied to a session cookie, on every POST.
JAR=$(mktemp)
CRUMB=$(curl -sf -c "$JAR" \
    'http://localhost:8080/crumbIssuer/api/xml?xpath=concat(//crumbRequestField,":",//crumb)')
curl -sf -b "$JAR" -X POST -H "$CRUMB" http://localhost:8080/job/erlang-llm-rpc/build
rm -f "$JAR"
echo "Build started: http://localhost:8080/job/erlang-llm-rpc/"
