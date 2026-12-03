#!/bin/sh
# Start the local Jenkins and run the pipeline once.
# Usage: [JENKINS_PORT=8080] jenkins/run.sh <git URL of this repository>
set -eu
REPO_URL=${1:?usage: jenkins/run.sh <git URL>}
PORT=${JENKINS_PORT:-8080}
URL="http://localhost:$PORT"
cd "$(dirname "$0")"

docker build -t erlang-llm-rpc-jenkins .
docker rm -f erlang-llm-rpc-jenkins >/dev/null 2>&1 || true
docker run -d --name erlang-llm-rpc-jenkins -p "$PORT":8080 \
    -e REPO_URL="$REPO_URL" \
    -v /var/run/docker.sock:/var/run/docker.sock \
    erlang-llm-rpc-jenkins

echo "Waiting for Jenkins on $URL ..."
until curl -sf "$URL/job/erlang-llm-rpc/api/json" >/dev/null; do sleep 3; done

# Jenkins wants a CSRF crumb, tied to a session cookie, on every POST.
JAR=$(mktemp)
CRUMB=$(curl -sf -c "$JAR" \
    "$URL/crumbIssuer/api/xml?xpath=concat(//crumbRequestField,\":\",//crumb)")
curl -sf -b "$JAR" -X POST -H "$CRUMB" "$URL/job/erlang-llm-rpc/build"
rm -f "$JAR"
echo "Build started: $URL/job/erlang-llm-rpc/"
