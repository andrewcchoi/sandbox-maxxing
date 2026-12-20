#!/usr/bin/env bats
#
# Unit tests for docker-safety-hook.sh
# Tests the PreToolUse hook for Docker command safety checks

# Calculate plugin root from test file location
BATS_TEST_DIR="$(cd "$(dirname "${BATS_TEST_FILENAME}")" && pwd)"
PLUGIN_ROOT="$(cd "$BATS_TEST_DIR/../../.." && pwd)"

load '../../helpers/test_helper'

# Path to the hook script
HOOK_SCRIPT="${PLUGIN_ROOT}/hooks/docker-safety-hook.sh"

@test "docker-safety-hook: safe command (docker ps) allows execution" {
  require_command jq

  # Create safe command input
  input=$(create_hook_input "Bash" "docker ps -a")

  # Run hook
  run bash "$HOOK_SCRIPT" <<< "$input"

  # Should allow (exit 0, no output)
  assert_success
  [ -z "$output" ]
}

@test "docker-safety-hook: safe command (docker images) allows execution" {
  require_command jq

  input=$(create_hook_input "Bash" "docker images --format json")
  run bash "$HOOK_SCRIPT" <<< "$input"

  assert_success
  [ -z "$output" ]
}

@test "docker-safety-hook: destructive command (docker rm) prompts user" {
  require_command jq

  input=$(create_hook_input "Bash" "docker rm my-container")
  run bash "$HOOK_SCRIPT" <<< "$input"

  # Should ask (exit 0 with JSON output)
  assert_success
  assert_output_contains '"permissionDecision": "ask"'
  assert_output_contains "Destructive Docker command detected"
}

@test "docker-safety-hook: destructive command (docker rmi) prompts user" {
  require_command jq

  input=$(create_hook_input "Bash" "docker rmi my-image:latest")
  run bash "$HOOK_SCRIPT" <<< "$input"

  assert_success
  assert_output_contains '"permissionDecision": "ask"'
  assert_output_contains "Destructive Docker command detected"
}

@test "docker-safety-hook: destructive command (docker prune) prompts user" {
  require_command jq

  input=$(create_hook_input "Bash" "docker system prune -af")
  run bash "$HOOK_SCRIPT" <<< "$input"

  assert_success
  assert_output_contains '"permissionDecision": "ask"'
  assert_output_contains "Destructive Docker command detected"
}

@test "docker-safety-hook: destructive command (docker compose down) prompts user" {
  require_command jq

  input=$(create_hook_input "Bash" "docker compose down -v")
  run bash "$HOOK_SCRIPT" <<< "$input"

  assert_success
  assert_output_contains '"permissionDecision": "ask"'
  assert_output_contains "Destructive Docker command detected"
}

@test "docker-safety-hook: destructive command (docker kill) prompts user" {
  require_command jq

  input=$(create_hook_input "Bash" "docker kill container-id")
  run bash "$HOOK_SCRIPT" <<< "$input"

  assert_success
  assert_output_contains '"permissionDecision": "ask"'
  assert_output_contains "Destructive Docker command detected"
}

@test "docker-safety-hook: privileged flag (--privileged) prompts user" {
  require_command jq

  input=$(create_hook_input "Bash" "docker run --privileged ubuntu bash")
  run bash "$HOOK_SCRIPT" <<< "$input"

  assert_success
  assert_output_contains '"permissionDecision": "ask"'
  assert_output_contains "Privileged container"
}

@test "docker-safety-hook: privileged flag (--cap-add=ALL) prompts user" {
  require_command jq

  input=$(create_hook_input "Bash" "docker run --cap-add=ALL ubuntu")
  run bash "$HOOK_SCRIPT" <<< "$input"

  assert_success
  assert_output_contains '"permissionDecision": "ask"'
  assert_output_contains "Privileged container"
}

@test "docker-safety-hook: host network flag (--net=host) prompts user" {
  require_command jq

  input=$(create_hook_input "Bash" "docker run --net=host nginx")
  run bash "$HOOK_SCRIPT" <<< "$input"

  assert_success
  assert_output_contains '"permissionDecision": "ask"'
  assert_output_contains "Privileged container"
}

@test "docker-safety-hook: host PID flag (--pid=host) prompts user" {
  require_command jq

  input=$(create_hook_input "Bash" "docker run --pid=host ubuntu")
  run bash "$HOOK_SCRIPT" <<< "$input"

  assert_success
  assert_output_contains '"permissionDecision": "ask"'
  assert_output_contains "Privileged container"
}

@test "docker-safety-hook: docker socket mount prompts user" {
  require_command jq

  input=$(create_hook_input "Bash" "docker run -v /var/run/docker.sock:/var/run/docker.sock ubuntu")
  run bash "$HOOK_SCRIPT" <<< "$input"

  assert_success
  assert_output_contains '"permissionDecision": "ask"'
  assert_output_contains "Privileged container"
}

@test "docker-safety-hook: root volume mount prompts user" {
  require_command jq

  input=$(create_hook_input "Bash" "docker run -v /:/host ubuntu")
  run bash "$HOOK_SCRIPT" <<< "$input"

  assert_success
  assert_output_contains '"permissionDecision": "ask"'
  assert_output_contains "Privileged container"
}

@test "docker-safety-hook: disruptive command (docker stop) prompts user" {
  require_command jq

  input=$(create_hook_input "Bash" "docker stop my-container")
  run bash "$HOOK_SCRIPT" <<< "$input"

  assert_success
  assert_output_contains '"permissionDecision": "ask"'
  assert_output_contains "stop/restart/pause"
}

@test "docker-safety-hook: disruptive command (docker restart) prompts user" {
  require_command jq

  input=$(create_hook_input "Bash" "docker restart my-container")
  run bash "$HOOK_SCRIPT" <<< "$input"

  assert_success
  assert_output_contains '"permissionDecision": "ask"'
  assert_output_contains "stop/restart/pause"
}

@test "docker-safety-hook: disruptive command (docker pause) prompts user" {
  require_command jq

  input=$(create_hook_input "Bash" "docker pause my-container")
  run bash "$HOOK_SCRIPT" <<< "$input"

  assert_success
  assert_output_contains '"permissionDecision": "ask"'
  assert_output_contains "stop/restart/pause"
}

@test "docker-safety-hook: malformed JSON allows execution (fail-open)" {
  # Test fail-open security model: if jq fails, allow the command
  input='{"broken json here'
  run bash "$HOOK_SCRIPT" <<< "$input"

  # Should allow (exit 0, no output)
  assert_success
  [ -z "$output" ]
}

@test "docker-safety-hook: empty input allows execution" {
  run bash "$HOOK_SCRIPT" <<< ""

  assert_success
  [ -z "$output" ]
}

@test "docker-safety-hook: missing command field allows execution" {
  require_command jq

  input='{"tool_name":"Bash","tool_input":{}}'
  run bash "$HOOK_SCRIPT" <<< "$input"

  assert_success
  [ -z "$output" ]
}

@test "docker-safety-hook: case insensitive matching (DOCKER RM)" {
  require_command jq

  input=$(create_hook_input "Bash" "DOCKER RM my-container")
  run bash "$HOOK_SCRIPT" <<< "$input"

  assert_success
  assert_output_contains '"permissionDecision": "ask"'
}

@test "docker-safety-hook: word boundary prevents false positive (thrm)" {
  require_command jq

  # "thrm" contains "rm" but shouldn't trigger
  input=$(create_hook_input "Bash" "docker run ubuntu thrm script.sh")
  run bash "$HOOK_SCRIPT" <<< "$input"

  # Should allow (no false positive)
  assert_success
  [ -z "$output" ]
}

@test "docker-safety-hook: multiple safe commands in pipeline" {
  require_command jq

  input=$(create_hook_input "Bash" "docker ps | grep nginx | wc -l")
  run bash "$HOOK_SCRIPT" <<< "$input"

  assert_success
  [ -z "$output" ]
}

@test "docker-safety-hook: JSON output is valid when prompting" {
  require_command jq

  input=$(create_hook_input "Bash" "docker rm test")
  run bash "$HOOK_SCRIPT" <<< "$input"

  assert_success

  # Validate JSON structure
  echo "$output" | jq -e '.hookSpecificOutput.hookEventName == "PreToolUse"' >/dev/null
  echo "$output" | jq -e '.hookSpecificOutput.permissionDecision == "ask"' >/dev/null
  echo "$output" | jq -e '.hookSpecificOutput.permissionDecisionReason' >/dev/null
}

@test "docker-safety-hook: large input handled (DoS protection)" {
  require_command jq

  # Create >1MB input (should be truncated)
  large_command=$(printf 'A%.0s' {1..2000000})
  input=$(create_hook_input "Bash" "$large_command")

  run bash "$HOOK_SCRIPT" <<< "$input"

  # Should still work (truncates to 1MB)
  assert_success
}

# --- Regression: false positives fixed by token-based parsing ---

@test "docker-safety-hook: allows docker run --rm (the eval false positive)" {
  require_command jq

  input=$(create_hook_input "Bash" "docker run --rm img ffmpeg -version")
  run bash "$HOOK_SCRIPT" <<< "$input"

  assert_success
  [ -z "$output" ]
}

@test "docker-safety-hook: allows docker run --rm with container rm arg" {
  require_command jq

  input=$(create_hook_input "Bash" "docker run --rm -v /data:/data img rm -rf /data/tmp")
  run bash "$HOOK_SCRIPT" <<< "$input"

  assert_success
  [ -z "$output" ]
}

@test "docker-safety-hook: allows docker exec running rm inside container" {
  require_command jq

  input=$(create_hook_input "Bash" "docker exec c rm /tmp/f")
  run bash "$HOOK_SCRIPT" <<< "$input"

  assert_success
  [ -z "$output" ]
}

@test "docker-safety-hook: allows rm after docker in a separate command" {
  require_command jq

  input=$(create_hook_input "Bash" "docker logs x | tail -5; rm -f out.txt")
  run bash "$HOOK_SCRIPT" <<< "$input"

  assert_success
  [ -z "$output" ]
}

@test "docker-safety-hook: allows rm after docker with &&" {
  require_command jq

  input=$(create_hook_input "Bash" "docker build -t img . && rm -rf build/")
  run bash "$HOOK_SCRIPT" <<< "$input"

  assert_success
  [ -z "$output" ]
}

@test "docker-safety-hook: allows --stop-timeout is not stop" {
  require_command jq

  input=$(create_hook_input "Bash" "docker run -d --stop-timeout 30 nginx")
  run bash "$HOOK_SCRIPT" <<< "$input"

  assert_success
  [ -z "$output" ]
}

@test "docker-safety-hook: allows --restart policy is not restart" {
  require_command jq

  input=$(create_hook_input "Bash" "docker run -d --restart unless-stopped nginx")
  run bash "$HOOK_SCRIPT" <<< "$input"

  assert_success
  [ -z "$output" ]
}

@test "docker-safety-hook: allows host dir with trailing slash is not root mount" {
  require_command jq

  input=$(create_hook_input "Bash" "docker run -v /home/me/out/:/out img")
  run bash "$HOOK_SCRIPT" <<< "$input"

  assert_success
  [ -z "$output" ]
}

@test "docker-safety-hook: allows named volume mount" {
  require_command jq

  input=$(create_hook_input "Bash" "docker run --mount type=volume,src=data,dst=/data img")
  run bash "$HOOK_SCRIPT" <<< "$input"

  assert_success
  [ -z "$output" ]
}

@test "docker-safety-hook: allows --network none" {
  require_command jq

  input=$(create_hook_input "Bash" "docker run --network none img")
  run bash "$HOOK_SCRIPT" <<< "$input"

  assert_success
  [ -z "$output" ]
}

@test "docker-safety-hook: allows compose up" {
  require_command jq

  input=$(create_hook_input "Bash" "docker compose -f a.yml up -d")
  run bash "$HOOK_SCRIPT" <<< "$input"

  assert_success
  [ -z "$output" ]
}

@test "docker-safety-hook: allows mention of docker without docker binary" {
  require_command jq

  input=$(create_hook_input "Bash" "grep -rn dockerfile .")
  run bash "$HOOK_SCRIPT" <<< "$input"

  assert_success
  [ -z "$output" ]
}

# --- Regression: gaps in the old regex that must now prompt ---

@test "docker-safety-hook: prompts on global --context option before rm" {
  require_command jq

  input=$(create_hook_input "Bash" "docker --context foo rm x")
  run bash "$HOOK_SCRIPT" <<< "$input"

  assert_success
  assert_output_contains '"permissionDecision": "ask"'
  assert_output_contains "Destructive"
}

@test "docker-safety-hook: prompts on global -H option before kill" {
  require_command jq

  input=$(create_hook_input "Bash" "docker -H unix:///x kill y")
  run bash "$HOOK_SCRIPT" <<< "$input"

  assert_success
  assert_output_contains '"permissionDecision": "ask"'
  assert_output_contains "Destructive"
}

@test "docker-safety-hook: prompts on --context= form before container rm" {
  require_command jq

  input=$(create_hook_input "Bash" "docker --context=foo container rm x")
  run bash "$HOOK_SCRIPT" <<< "$input"

  assert_success
  assert_output_contains '"permissionDecision": "ask"'
  assert_output_contains "Destructive"
}

@test "docker-safety-hook: prompts on container rm" {
  require_command jq

  input=$(create_hook_input "Bash" "docker container rm abc")
  run bash "$HOOK_SCRIPT" <<< "$input"

  assert_success
  assert_output_contains '"permissionDecision": "ask"'
  assert_output_contains "Destructive"
}

@test "docker-safety-hook: prompts on image prune" {
  require_command jq

  input=$(create_hook_input "Bash" "docker image prune -af")
  run bash "$HOOK_SCRIPT" <<< "$input"

  assert_success
  assert_output_contains '"permissionDecision": "ask"'
  assert_output_contains "Destructive"
}

@test "docker-safety-hook: prompts on volume rm" {
  require_command jq

  input=$(create_hook_input "Bash" "docker volume rm data")
  run bash "$HOOK_SCRIPT" <<< "$input"

  assert_success
  assert_output_contains '"permissionDecision": "ask"'
  assert_output_contains "Destructive"
}

@test "docker-safety-hook: prompts on compose with options then down" {
  require_command jq

  input=$(create_hook_input "Bash" "docker compose -f a.yml -p proj down -v")
  run bash "$HOOK_SCRIPT" <<< "$input"

  assert_success
  assert_output_contains '"permissionDecision": "ask"'
  assert_output_contains "Destructive"
}

@test "docker-safety-hook: prompts on legacy docker-compose down" {
  require_command jq

  input=$(create_hook_input "Bash" "docker-compose down")
  run bash "$HOOK_SCRIPT" <<< "$input"

  assert_success
  assert_output_contains '"permissionDecision": "ask"'
  assert_output_contains "Destructive"
}

@test "docker-safety-hook: prompts on rm via command substitution" {
  require_command jq

  input=$(create_hook_input "Bash" "docker rm \$(docker ps -aq)")
  run bash "$HOOK_SCRIPT" <<< "$input"

  assert_success
  assert_output_contains '"permissionDecision": "ask"'
  assert_output_contains "Destructive"
}

@test "docker-safety-hook: prompts on rm via xargs" {
  require_command jq

  input=$(create_hook_input "Bash" "docker ps -aq | xargs docker rm")
  run bash "$HOOK_SCRIPT" <<< "$input"

  assert_success
  assert_output_contains '"permissionDecision": "ask"'
  assert_output_contains "Destructive"
}

@test "docker-safety-hook: prompts on rm via sh -c with quotes" {
  require_command jq

  input=$(create_hook_input "Bash" "sh -c 'docker rm x'")
  run bash "$HOOK_SCRIPT" <<< "$input"

  assert_success
  assert_output_contains '"permissionDecision": "ask"'
  assert_output_contains "Destructive"
}

@test "docker-safety-hook: prompts on sudo docker kill" {
  require_command jq

  input=$(create_hook_input "Bash" "sudo docker kill c")
  run bash "$HOOK_SCRIPT" <<< "$input"

  assert_success
  assert_output_contains '"permissionDecision": "ask"'
  assert_output_contains "Destructive"
}

@test "docker-safety-hook: prompts on full path binary" {
  require_command jq

  input=$(create_hook_input "Bash" "/usr/bin/docker rmi img")
  run bash "$HOOK_SCRIPT" <<< "$input"

  assert_success
  assert_output_contains '"permissionDecision": "ask"'
  assert_output_contains "Destructive"
}

@test "docker-safety-hook: prompts on --mount bind of host root" {
  require_command jq

  input=$(create_hook_input "Bash" "docker run --mount type=bind,src=/,dst=/h img")
  run bash "$HOOK_SCRIPT" <<< "$input"

  assert_success
  assert_output_contains '"permissionDecision": "ask"'
  assert_output_contains "Privileged"
}

@test "docker-safety-hook: prompts on -v root mount with space and quotes" {
  require_command jq

  input=$(create_hook_input "Bash" "docker run -v '/:/host' img")
  run bash "$HOOK_SCRIPT" <<< "$input"

  assert_success
  assert_output_contains '"permissionDecision": "ask"'
  assert_output_contains "Privileged"
}

@test "docker-safety-hook: prompts on --network host (space form)" {
  require_command jq

  input=$(create_hook_input "Bash" "docker run --network host img")
  run bash "$HOOK_SCRIPT" <<< "$input"

  assert_success
  assert_output_contains '"permissionDecision": "ask"'
  assert_output_contains "Privileged"
}

@test "docker-safety-hook: prompts on --cap-add SYS_ADMIN (space form)" {
  require_command jq

  input=$(create_hook_input "Bash" "docker run --cap-add SYS_ADMIN img")
  run bash "$HOOK_SCRIPT" <<< "$input"

  assert_success
  assert_output_contains '"permissionDecision": "ask"'
  assert_output_contains "Privileged"
}

@test "docker-safety-hook: prompts on container run --privileged" {
  require_command jq

  input=$(create_hook_input "Bash" "docker container run --privileged img")
  run bash "$HOOK_SCRIPT" <<< "$input"

  assert_success
  assert_output_contains '"permissionDecision": "ask"'
  assert_output_contains "Privileged"
}

@test "docker-safety-hook: prompts on container stop" {
  require_command jq

  input=$(create_hook_input "Bash" "docker container stop c")
  run bash "$HOOK_SCRIPT" <<< "$input"

  assert_success
  assert_output_contains '"permissionDecision": "ask"'
  assert_output_contains "stop/restart/pause"
}

@test "docker-safety-hook: prompts on compose restart" {
  require_command jq

  input=$(create_hook_input "Bash" "docker compose restart web")
  run bash "$HOOK_SCRIPT" <<< "$input"

  assert_success
  assert_output_contains '"permissionDecision": "ask"'
  assert_output_contains "stop/restart/pause"
}

# --- Hardening: escapes, continuations, aliases, path normalization ---
# Built with jq so backslashes/newlines/quotes are JSON-escaped correctly.
jq_hook_input() { printf '%b' "$1" | jq -Rs '{tool_name:"Bash",tool_input:{command:.}}'; }

@test "docker-safety-hook: prompts on attached -v value (-v/:/h)" {
  require_command jq

  input=$(jq_hook_input "docker run -v/:/h img")
  run bash "$HOOK_SCRIPT" <<< "$input"

  assert_success
  assert_output_contains '"permissionDecision": "ask"'
  assert_output_contains "Privileged"
}

@test "docker-safety-hook: prompts on bundled short flags ending in v" {
  require_command jq

  input=$(jq_hook_input "docker run -itv /:/h img")
  run bash "$HOOK_SCRIPT" <<< "$input"

  assert_success
  assert_output_contains '"permissionDecision": "ask"'
  assert_output_contains "Privileged"
}

@test "docker-safety-hook: prompts on non-canonical root mount (//)" {
  require_command jq

  input=$(jq_hook_input "docker run -v //:/h img")
  run bash "$HOOK_SCRIPT" <<< "$input"

  assert_success
  assert_output_contains '"permissionDecision": "ask"'
  assert_output_contains "Privileged"
}

@test "docker-safety-hook: prompts on non-canonical root mount (/x/..)" {
  require_command jq

  input=$(jq_hook_input "docker run -v /x/..:/h img")
  run bash "$HOOK_SCRIPT" <<< "$input"

  assert_success
  assert_output_contains '"permissionDecision": "ask"'
  assert_output_contains "Privileged"
}

@test "docker-safety-hook: prompts on --mount source=/. " {
  require_command jq

  input=$(jq_hook_input "docker run --mount type=bind,source=/.,dst=/h img")
  run bash "$HOOK_SCRIPT" <<< "$input"

  assert_success
  assert_output_contains '"permissionDecision": "ask"'
  assert_output_contains "Privileged"
}

@test "docker-safety-hook: prompts on --privileged=1" {
  require_command jq

  input=$(jq_hook_input "docker run --privileged=1 img")
  run bash "$HOOK_SCRIPT" <<< "$input"

  assert_success
  assert_output_contains '"permissionDecision": "ask"'
  assert_output_contains "Privileged"
}

@test "docker-safety-hook: prompts on image remove alias" {
  require_command jq

  input=$(jq_hook_input "docker image remove img")
  run bash "$HOOK_SCRIPT" <<< "$input"

  assert_success
  assert_output_contains '"permissionDecision": "ask"'
  assert_output_contains "Destructive"
}

@test "docker-safety-hook: prompts on container remove alias" {
  require_command jq

  input=$(jq_hook_input "docker container remove c")
  run bash "$HOOK_SCRIPT" <<< "$input"

  assert_success
  assert_output_contains '"permissionDecision": "ask"'
  assert_output_contains "Destructive"
}

@test "docker-safety-hook: prompts on backslash-newline continuation" {
  require_command jq

  input=$(jq_hook_input 'docker \\\n  rm x')
  run bash "$HOOK_SCRIPT" <<< "$input"

  assert_success
  assert_output_contains '"permissionDecision": "ask"'
  assert_output_contains "Destructive"
}

@test "docker-safety-hook: prompts on backslash escapes (d\\ocker r\\m)" {
  require_command jq

  input=$(jq_hook_input "d\\ocker r\\m x")
  run bash "$HOOK_SCRIPT" <<< "$input"

  assert_success
  assert_output_contains '"permissionDecision": "ask"'
  assert_output_contains "Destructive"
}

@test "docker-safety-hook: prompts on quoted binary name (d\"o\"cker)" {
  require_command jq

  input=$(jq_hook_input "d\"o\"cker rm x")
  run bash "$HOOK_SCRIPT" <<< "$input"

  assert_success
  assert_output_contains '"permissionDecision": "ask"'
  assert_output_contains "Destructive"
}

@test "docker-safety-hook: allows --privileged=false" {
  require_command jq

  input=$(jq_hook_input "docker run --privileged=false img")
  run bash "$HOOK_SCRIPT" <<< "$input"

  assert_success
  [ -z "$output" ]
}

@test "docker-safety-hook: allows continuation that does not form rm (r\\<nl>m is rm, r<sp>m is not)" {
  require_command jq

  input=$(jq_hook_input "docker r m x")
  run bash "$HOOK_SCRIPT" <<< "$input"

  assert_success
  [ -z "$output" ]
}

# --- Hardening round 2: short-flag bundles, root aliases, sensitive host paths ---

@test "docker-safety-hook: prompts on bundle with attached value (-itv/:/h)" {
  require_command jq

  input=$(jq_hook_input 'docker run -itv/:/h img')
  run bash "$HOOK_SCRIPT" <<< "$input"

  assert_success
  assert_output_contains '"permissionDecision": "ask"'
  assert_output_contains "Privileged"
}

@test "docker-safety-hook: prompts on /proc/self/root alias" {
  require_command jq

  input=$(jq_hook_input 'docker run -v /proc/self/root:/h img')
  run bash "$HOOK_SCRIPT" <<< "$input"

  assert_success
  assert_output_contains '"permissionDecision": "ask"'
  assert_output_contains "Privileged"
}

@test "docker-safety-hook: prompts on --mount src=/proc/1/root" {
  require_command jq

  input=$(jq_hook_input 'docker run --mount type=bind,src=/proc/1/root,dst=/h img')
  run bash "$HOOK_SCRIPT" <<< "$input"

  assert_success
  assert_output_contains '"permissionDecision": "ask"'
  assert_output_contains "Privileged"
}

@test "docker-safety-hook: prompts on /etc bind mount" {
  require_command jq

  input=$(jq_hook_input 'docker run -v /etc:/e img')
  run bash "$HOOK_SCRIPT" <<< "$input"

  assert_success
  assert_output_contains '"permissionDecision": "ask"'
  assert_output_contains "Privileged"
}

@test "docker-safety-hook: prompts on /home parent bind mount" {
  require_command jq

  input=$(jq_hook_input 'docker run -v /home:/h img')
  run bash "$HOOK_SCRIPT" <<< "$input"

  assert_success
  assert_output_contains '"permissionDecision": "ask"'
  assert_output_contains "Privileged"
}

@test "docker-safety-hook: allows project dir under /home read-only" {
  require_command jq

  input=$(jq_hook_input 'docker run --rm -v /home/me/proj:/repo:ro -v /tmp/claude-1000/x:/work img')
  run bash "$HOOK_SCRIPT" <<< "$input"

  assert_success
  [ -z "$output" ]
}

@test "docker-safety-hook: allows attached non-sensitive -v value" {
  require_command jq

  input=$(jq_hook_input 'docker run -v/srv/data:/d img')
  run bash "$HOOK_SCRIPT" <<< "$input"

  assert_success
  [ -z "$output" ]
}

@test "docker-safety-hook: prompts on symlink resolving to /" {
  require_command jq

  link="$BATS_TEST_TMPDIR/rootlink"; ln -sfn / "$link"
  input=$(jq_hook_input "docker run -v $link:/h img")
  run bash "$HOOK_SCRIPT" <<< "$input"

  assert_success
  assert_output_contains '"permissionDecision": "ask"'
}

# --- Hardening round 3: source expansion, socket case, -v= in bundles ---

@test "docker-safety-hook: prompts on bundle with = before value (-itv=/:/h)" {
  require_command jq

  input=$(jq_hook_input 'docker run -itv=/:/h img')
  run bash "$HOOK_SCRIPT" <<< "$input"

  assert_success
  assert_output_contains '"permissionDecision": "ask"'
  assert_output_contains "Privileged"
}

@test "docker-safety-hook: prompts on docker socket in other case" {
  require_command jq

  input=$(jq_hook_input 'docker run -v /var/run/Docker.Sock:/s img')
  run bash "$HOOK_SCRIPT" <<< "$input"

  assert_success
  assert_output_contains '"permissionDecision": "ask"'
  assert_output_contains "Privileged"
}

@test "docker-safety-hook: prompts on relative path escaping to /" {
  require_command jq

  input=$(jq_hook_input 'docker run -v ../../../../../../../../../..:/h img')
  run bash "$HOOK_SCRIPT" <<< "$input"

  assert_success
  assert_output_contains '"permissionDecision": "ask"'
  assert_output_contains "Privileged"
}

@test "docker-safety-hook: prompts on unknown variable source" {
  require_command jq

  input=$(jq_hook_input 'docker run -v $X:/h img')
  run bash "$HOOK_SCRIPT" <<< "$input"

  assert_success
  assert_output_contains '"permissionDecision": "ask"'
  assert_output_contains "Can't tell which host path"
}

@test "docker-safety-hook: prompts on command substitution source" {
  require_command jq

  input=$(jq_hook_input 'docker run -v $(pwd)/x:/h img')
  run bash "$HOOK_SCRIPT" <<< "$input"

  assert_success
  assert_output_contains '"permissionDecision": "ask"'
  assert_output_contains "Can't tell which host path"
}

@test "docker-safety-hook: prompts on --mount src from command substitution" {
  require_command jq

  input=$(jq_hook_input 'docker run --mount type=bind,src=$(pwd),dst=/w img')
  run bash "$HOOK_SCRIPT" <<< "$input"

  assert_success
  assert_output_contains '"permissionDecision": "ask"'
  assert_output_contains "Can't tell which host path"
}

@test "docker-safety-hook: allows $PWD source" {
  require_command jq

  input=$(jq_hook_input 'docker run -v $PWD:/work img')
  run bash "$HOOK_SCRIPT" <<< "$input"

  assert_success
  [ -z "$output" ]
}

@test "docker-safety-hook: allows ~ subdir source" {
  require_command jq

  input=$(jq_hook_input 'docker run -v ~/proj:/p img')
  run bash "$HOOK_SCRIPT" <<< "$input"

  assert_success
  [ -z "$output" ]
}

@test "docker-safety-hook: allows relative ./out source" {
  require_command jq

  input=$(jq_hook_input 'docker run -v ./out:/out img')
  run bash "$HOOK_SCRIPT" <<< "$input"

  assert_success
  [ -z "$output" ]
}

# --- Hardening round 4: exact var names, ~user, cut substitutions, cd/env taint, globs ---

@test "docker-safety-hook: prompts on $HOMEX (not $HOME)" {
  require_command jq

  input=$(jq_hook_input 'docker run -v $HOMEX/y:/h img')
  run bash "$HOOK_SCRIPT" <<< "$input"

  assert_success
  assert_output_contains '"permissionDecision": "ask"'
  assert_output_contains "Can't tell which host path"
}

@test "docker-safety-hook: prompts on ~user expansion" {
  require_command jq

  input=$(jq_hook_input 'docker run -v ~root:/h img')
  run bash "$HOOK_SCRIPT" <<< "$input"

  assert_success
  assert_output_contains '"permissionDecision": "ask"'
  assert_output_contains "Can't tell which host path"
}

@test "docker-safety-hook: prompts on substitution in the middle of a path" {
  require_command jq

  input=$(jq_hook_input 'docker run -v /tmp/$(echo ../..)/:/h img')
  run bash "$HOOK_SCRIPT" <<< "$input"

  assert_success
  assert_output_contains '"permissionDecision": "ask"'
  assert_output_contains "Can't tell which host path"
}

@test "docker-safety-hook: prompts on backtick in the middle of a path" {
  require_command jq

  input=$(jq_hook_input 'docker run -v /tmp/`echo ..`:/h img')
  run bash "$HOOK_SCRIPT" <<< "$input"

  assert_success
  assert_output_contains '"permissionDecision": "ask"'
  assert_output_contains "Can't tell which host path"
}

@test "docker-safety-hook: prompts on relative source after cd to a literal sensitive dir" {
  require_command jq

  input=$(jq_hook_input 'cd / && docker run -v .:/h img')
  run bash "$HOOK_SCRIPT" <<< "$input"

  assert_success
  assert_output_contains '"permissionDecision": "ask"'
  assert_output_contains "Privileged"
}

@test "docker-safety-hook: allows relative source after cd to a literal absolute dir" {
  require_command jq

  input=$(jq_hook_input 'cd /home/user/project && docker run -v ./src:/src img')
  run bash "$HOOK_SCRIPT" <<< "$input"

  assert_success
  [ -z "$output" ]
}

@test "docker-safety-hook: prompts on relative source after a cd that can't be resolved" {
  require_command jq

  input=$(jq_hook_input 'cd sub && docker run -v .:/h img')
  run bash "$HOOK_SCRIPT" <<< "$input"

  assert_success
  assert_output_contains '"permissionDecision": "ask"'
  assert_output_contains "Can't tell which host path \`.\` mounts"
}

@test "docker-safety-hook: prompts on ~ after inline HOME= prefix" {
  require_command jq

  input=$(jq_hook_input 'HOME=/ docker run -v ~:/h img')
  run bash "$HOOK_SCRIPT" <<< "$input"

  assert_success
  assert_output_contains '"permissionDecision": "ask"'
  assert_output_contains "Can't tell which host path"
}

@test "docker-safety-hook: prompts on $HOME after export" {
  require_command jq

  input=$(jq_hook_input 'export HOME=/; docker run -v $HOME:/h img')
  run bash "$HOOK_SCRIPT" <<< "$input"

  assert_success
  assert_output_contains '"permissionDecision": "ask"'
  assert_output_contains "Can't tell which host path"
}

@test "docker-safety-hook: prompts on glob in source" {
  require_command jq

  input=$(jq_hook_input 'docker run -v /e*c:/h img')
  run bash "$HOOK_SCRIPT" <<< "$input"

  assert_success
  assert_output_contains '"permissionDecision": "ask"'
  assert_output_contains "Can't tell which host path"
}

@test "docker-safety-hook: prompts on brace expansion in source" {
  require_command jq

  input=$(jq_hook_input 'docker run -v /{etc,x}:/h img')
  run bash "$HOOK_SCRIPT" <<< "$input"

  assert_success
  assert_output_contains '"permissionDecision": "ask"'
  assert_output_contains "Can't tell which host path"
}

@test "docker-safety-hook: allows relative source after unrelated command" {
  require_command jq

  input=$(jq_hook_input 'ls foo.txt && docker run -v ./out:/o img')
  run bash "$HOOK_SCRIPT" <<< "$input"

  assert_success
  [ -z "$output" ]
}

@test "docker-safety-hook: allows absolute source with -e VAR=" {
  require_command jq

  input=$(jq_hook_input 'docker run -e A=1 -v /srv/d:/d img')
  run bash "$HOOK_SCRIPT" <<< "$input"

  assert_success
  [ -z "$output" ]
}

# --- Hardening round 5 ---

@test "docker-safety-hook: prompts on glob after ${HOME} prefix" {
  require_command jq

  input=$(jq_hook_input 'docker run -v ${HOME}/../../e*c:/h img')
  run bash "$HOOK_SCRIPT" <<< "$input"

  assert_success
  assert_output_contains '"permissionDecision": "ask"'
}

@test "docker-safety-hook: allows plain ${HOME} subdir" {
  require_command jq

  input=$(jq_hook_input 'docker run -v ${HOME}/proj:/p img')
  run bash "$HOOK_SCRIPT" <<< "$input"

  assert_success
  [ -z "$output" ]
}

@test "docker-safety-hook: prompts on relative source after /usr/bin/env cd" {
  require_command jq

  input=$(jq_hook_input '/usr/bin/env; docker run -v ./x:/h img')
  run bash "$HOOK_SCRIPT" <<< "$input"

  assert_success
  assert_output_contains '"permissionDecision": "ask"'
}

@test "docker-safety-hook: prompts on $HOME source after printf -v HOME" {
  require_command jq

  input=$(jq_hook_input 'printf -v HOME /; docker run -v $HOME:/h img')
  run bash "$HOOK_SCRIPT" <<< "$input"

  assert_success
  assert_output_contains '"permissionDecision": "ask"'
}

@test "docker-safety-hook: prompts on $HOME source inside for HOME loop" {
  require_command jq

  input=$(jq_hook_input 'for HOME in /; do docker run -v $HOME:/h img; done')
  run bash "$HOOK_SCRIPT" <<< "$input"

  assert_success
  assert_output_contains '"permissionDecision": "ask"'
}

@test "docker-safety-hook: prompts when cd follows docker inside a loop" {
  require_command jq

  input=$(jq_hook_input 'while :; do docker run -v ./x:/h img; cd /; done')
  run bash "$HOOK_SCRIPT" <<< "$input"

  assert_success
  assert_output_contains '"permissionDecision": "ask"'
}

@test "docker-safety-hook: docker -e VAR= does not taint a later relative source" {
  require_command jq

  input=$(jq_hook_input 'docker run -e A=1 img true && docker run -v ./o:/o img')
  run bash "$HOOK_SCRIPT" <<< "$input"

  assert_success
  [ -z "$output" ]
}

# --- Data vs. shell: heredoc bodies, interpreter code, container command lines ---

@test "docker-safety-hook: allows container command -v after image (run)" {
  require_command jq

  input=$(jq_hook_input "docker run --rm img pytest -v")
  run bash "$HOOK_SCRIPT" <<< "$input"

  assert_success
  [ -z "$output" ]
}

@test "docker-safety-hook: allows container command -v after container (exec)" {
  require_command jq

  input=$(jq_hook_input "docker exec app python -m pytest -x -v")
  run bash "$HOOK_SCRIPT" <<< "$input"

  assert_success
  [ -z "$output" ]
}

@test "docker-safety-hook: allows container command -lv bundle after image" {
  require_command jq

  input=$(jq_hook_input "docker run --rm img ls -lv")
  run bash "$HOOK_SCRIPT" <<< "$input"

  assert_success
  [ -z "$output" ]
}

@test "docker-safety-hook: allows compose run service command -v" {
  require_command jq

  input=$(jq_hook_input "docker compose run --rm app pytest -v")
  run bash "$HOOK_SCRIPT" <<< "$input"

  assert_success
  [ -z "$output" ]
}

@test "docker-safety-hook: allows sh -c string inside exec after container" {
  require_command jq

  input=$(jq_hook_input "docker exec -it app sh -c \"pytest -v\"")
  run bash "$HOOK_SCRIPT" <<< "$input"

  assert_success
  [ -z "$output" ]
}

@test "docker-safety-hook: allows heredoc body that only mentions docker" {
  require_command jq

  input=$(jq_hook_input "python3 - <<'EOF'\ncases = [\"docker rm x\", \"docker run --privileged img\"]\nEOF")
  run bash "$HOOK_SCRIPT" <<< "$input"

  assert_success
  [ -z "$output" ]
}

@test "docker-safety-hook: allows unquoted heredoc data without substitution" {
  require_command jq

  input=$(jq_hook_input "cat > README.md <<EOF\nrun docker compose down to stop\nEOF")
  run bash "$HOOK_SCRIPT" <<< "$input"

  assert_success
  [ -z "$output" ]
}

@test "docker-safety-hook: allows quoted heredoc keeps \$( literal" {
  require_command jq

  input=$(jq_hook_input "cat > f <<'EOF'\n\$(docker rm x)\nEOF")
  run bash "$HOOK_SCRIPT" <<< "$input"

  assert_success
  [ -z "$output" ]
}

@test "docker-safety-hook: allows python -c code with for loop and \$PWD mount" {
  require_command jq

  input=$(jq_hook_input "docker run --rm -v \"\$PWD/src:/src:ro\" img python -c \"import x\nfor p in y: pass\"")
  run bash "$HOOK_SCRIPT" <<< "$input"

  assert_success
  [ -z "$output" ]
}

@test "docker-safety-hook: allows node -e code mentioning docker rm" {
  require_command jq

  input=$(jq_hook_input "node -e \"console.log('docker rm x')\"")
  run bash "$HOOK_SCRIPT" <<< "$input"

  assert_success
  [ -z "$output" ]
}

@test "docker-safety-hook: prompts on value flags before root mount" {
  require_command jq

  input=$(jq_hook_input "docker run --rm -it -e A=1 -p 80:80 -v /:/h img")
  run bash "$HOOK_SCRIPT" <<< "$input"

  assert_success
  assert_output_contains '"permissionDecision": "ask"'
  assert_output_contains "Privileged"
}

@test "docker-safety-hook: prompts on -P boolean before root mount" {
  require_command jq

  input=$(jq_hook_input "docker run -P -v /:/h img")
  run bash "$HOOK_SCRIPT" <<< "$input"

  assert_success
  assert_output_contains '"permissionDecision": "ask"'
  assert_output_contains "Privileged"
}

@test "docker-safety-hook: prompts on value flag before --privileged" {
  require_command jq

  input=$(jq_hook_input "docker run --name x --privileged img")
  run bash "$HOOK_SCRIPT" <<< "$input"

  assert_success
  assert_output_contains '"permissionDecision": "ask"'
  assert_output_contains "Privileged"
}

@test "docker-safety-hook: prompts on heredoc fed to bash" {
  require_command jq

  input=$(jq_hook_input "bash <<EOF\ndocker rm x\nEOF")
  run bash "$HOOK_SCRIPT" <<< "$input"

  assert_success
  assert_output_contains '"permissionDecision": "ask"'
  assert_output_contains "Destructive"
}

@test "docker-safety-hook: prompts on heredoc piped to sh" {
  require_command jq

  input=$(jq_hook_input "cat <<EOF | sh\ndocker rm x\nEOF")
  run bash "$HOOK_SCRIPT" <<< "$input"

  assert_success
  assert_output_contains '"permissionDecision": "ask"'
  assert_output_contains "Destructive"
}

@test "docker-safety-hook: prompts on heredoc sent over ssh" {
  require_command jq

  input=$(jq_hook_input "ssh host <<EOF\ndocker rm x\nEOF")
  run bash "$HOOK_SCRIPT" <<< "$input"

  assert_success
  assert_output_contains '"permissionDecision": "ask"'
  assert_output_contains "Destructive"
}

@test "docker-safety-hook: prompts on command after a heredoc ends" {
  require_command jq

  input=$(jq_hook_input "cat > f <<'EOF'\nhello\nEOF\ndocker rm x")
  run bash "$HOOK_SCRIPT" <<< "$input"

  assert_success
  assert_output_contains '"permissionDecision": "ask"'
  assert_output_contains "Destructive"
}

@test "docker-safety-hook: prompts on command substitution in unquoted heredoc" {
  require_command jq

  input=$(jq_hook_input "cat > f <<EOF\n\$(docker rm x)\nEOF")
  run bash "$HOOK_SCRIPT" <<< "$input"

  assert_success
  assert_output_contains '"permissionDecision": "ask"'
  assert_output_contains "Destructive"
}

@test "docker-safety-hook: prompts on quoted << is not a heredoc" {
  require_command jq

  input=$(jq_hook_input "echo \"a <<EOF\"\ndocker rm x")
  run bash "$HOOK_SCRIPT" <<< "$input"

  assert_success
  assert_output_contains '"permissionDecision": "ask"'
  assert_output_contains "Destructive"
}

@test "docker-safety-hook: prompts on <<< here-string is not a heredoc" {
  require_command jq

  input=$(jq_hook_input "grep x <<< \"y\"\ndocker rm x")
  run bash "$HOOK_SCRIPT" <<< "$input"

  assert_success
  assert_output_contains '"permissionDecision": "ask"'
  assert_output_contains "Destructive"
}

@test "docker-safety-hook: prompts on <<- heredoc with tab-indented delimiter" {
  require_command jq

  input=$(jq_hook_input "cat <<-EOF\n\thi\n\tEOF\ndocker rm x")
  run bash "$HOOK_SCRIPT" <<< "$input"

  assert_success
  assert_output_contains '"permissionDecision": "ask"'
  assert_output_contains "Destructive"
}

@test "docker-safety-hook: prompts on two heredocs on one line" {
  require_command jq

  input=$(jq_hook_input "cat <<A <<B\na\nA\nb\nB\ndocker kill c")
  run bash "$HOOK_SCRIPT" <<< "$input"

  assert_success
  assert_output_contains '"permissionDecision": "ask"'
  assert_output_contains "Destructive"
}

@test "docker-safety-hook: prompts on docker after python -c in next command" {
  require_command jq

  input=$(jq_hook_input "python3 -c \"print(1)\"; docker rm x")
  run bash "$HOOK_SCRIPT" <<< "$input"

  assert_success
  assert_output_contains '"permissionDecision": "ask"'
  assert_output_contains "Destructive"
}

@test "docker-safety-hook: large heredoc mentioning docker is fast" {
  require_command jq

  local body i
  body='cat > README.md <<EOF'
  for i in $(seq 1 400); do body="$body"$'\n'"Line $i: run docker compose up and check the logs"; done
  body="$body"$'\n'EOF
  input=$(jq -n --arg c "$body" '{tool_input:{command:$c}}')
  local start=$SECONDS
  run bash "$HOOK_SCRIPT" <<< "$input"

  assert_success
  [ -z "$output" ]
  # Was ~18 s when every token forked; now well under a second.
  [ $((SECONDS - start)) -lt 3 ]
}

# --- Issue #398: literal values, cd, and options after substitutions ---
# Same shape as the issue's t(): the command runs in /home/user/project.

cwd_hook_input() { printf '%b' "$1" | jq -Rs '{cwd:"/home/user/project",tool_name:"Bash",tool_input:{command:.}}'; }

# hook_decision CMD: sets $decision to ask or pass, $output to the raw output
hook_decision() {
  local input
  input=$(cwd_hook_input "$1")
  run bash "$HOOK_SCRIPT" <<< "$input"
  [ "$status" -eq 0 ]
  if [ -z "$output" ]; then decision=pass; else
    decision=$(printf '%s' "$output" | jq -r '.hookSpecificOutput.permissionDecision')
  fi
}

@test "docker-safety-hook: issue 398 row 1: relative ./src mount passes" {
  require_command jq
  hook_decision 'docker run --rm -v ./src:/app/src:ro img python x.py'
  [ "$decision" = pass ]
}

@test "docker-safety-hook: issue 398 row 2: absolute /tmp/scratch mount passes" {
  require_command jq
  hook_decision 'docker run --rm -v /tmp/scratch/a.py:/a.py:ro img python /a.py'
  [ "$decision" = pass ]
}

@test "docker-safety-hook: issue 398 row 3: cd to literal dir then ./src passes" {
  require_command jq
  hook_decision 'cd /home/user/project; docker run --rm -v ./src:/app/src:ro img python x.py'
  [ "$decision" = pass ]
}

@test "docker-safety-hook: issue 398 row 4: cd to literal dir then \$PWD/src passes" {
  require_command jq
  hook_decision 'cd /home/user/project; docker run --rm -v "$PWD/src:/app/src:ro" img python x.py'
  [ "$decision" = pass ]
}

@test "docker-safety-hook: issue 398 row 5: literal S= then \$S/a.py passes" {
  require_command jq
  hook_decision 'S=/tmp/scratch; docker run --rm -v $S/a.py:/a.py:ro img python /a.py'
  [ "$decision" = pass ]
}

@test "docker-safety-hook: issue 398 row 6: S=/ then \$S asks" {
  require_command jq
  hook_decision 'S=/; docker run --rm -v $S:/host img sh'
  [ "$decision" = ask ]
  assert_output_contains "Privileged"
}

@test "docker-safety-hook: issue 398 row 7: literal / mount asks" {
  require_command jq
  hook_decision 'docker run --rm -v /:/host img sh'
  [ "$decision" = ask ]
  assert_output_contains "Privileged"
}

@test "docker-safety-hook: issue 398 row 8: \$(id -u) does not hide a later / mount" {
  require_command jq
  hook_decision 'docker run --rm --user $(id -u) -v /:/host img sh'
  [ "$decision" = ask ]
  assert_output_contains "Privileged"
}

@test "docker-safety-hook: issue 398 row 9: backticks do not hide a later / mount" {
  require_command jq
  hook_decision 'docker run --rm --user `id -u` -v /:/host img sh'
  [ "$decision" = ask ]
  assert_output_contains "Privileged"
}

@test "docker-safety-hook: issue 398 row 10: two substitutions do not hide --privileged" {
  require_command jq
  hook_decision 'docker run --rm --user $(id -u):$(id -g) --privileged img sh'
  [ "$decision" = ask ]
  assert_output_contains "Privileged"
}

@test "docker-safety-hook: issue 398 row 11: quoted substitution does not hide the docker socket" {
  require_command jq
  hook_decision 'docker run --rm --name "$(date +%s)" -v /var/run/docker.sock:/var/run/docker.sock img sh'
  [ "$decision" = ask ]
  assert_output_contains "Privileged"
}

# expect_decision CMD ask|pass [MESSAGE-SUBSTRING]
expect_decision() {
  hook_decision "$1"
  if [ "$decision" != "$2" ]; then
    echo "expected $2, got $decision for: $1" >&2
    echo "$output" >&2
    return 1
  fi
  if [ -n "${3:-}" ]; then assert_output_contains "$3"; fi
}

# --- Issue #398: unresolved sources get their own message ---

@test "docker-safety-hook: unresolved mount message names the variable source" {
  require_command jq
  expect_decision 'docker run --rm -v $S/a.py:/a.py:ro img' ask "Can't tell which host path \`\$S/a.py\` mounts. Use a literal absolute path to avoid this prompt."
}

@test "docker-safety-hook: unresolved mount message names a substitution as written" {
  require_command jq
  expect_decision 'docker run -v "$(pwd)/x":/h img' ask "Can't tell which host path \`\$(pwd)/x\` mounts"
}

@test "docker-safety-hook: unresolved --mount message names the src field" {
  require_command jq
  expect_decision 'docker run --mount type=bind,src=$(pwd),dst=/w img' ask "Can't tell which host path \`\$(pwd)\` mounts"
}

@test "docker-safety-hook: Privileged message wins over an unresolved source" {
  require_command jq
  expect_decision 'docker run -v $X:/x --privileged img' ask "Privileged"
}

@test "docker-safety-hook: substitution as a whole option asks" {
  require_command jq
  expect_decision 'docker run $(echo --privileged) img' ask "Can't tell what \`\$(echo --privileged)\` expands to"
}

@test "docker-safety-hook: variable in the image slot passes" {
  require_command jq
  expect_decision 'docker run --rm "$IMAGE" true' pass
}

@test "docker-safety-hook: known literal variable in the image slot passes" {
  require_command jq
  expect_decision 'IMG=alpine; docker run --rm $IMG true' pass
}

# --- Issue #398: keep asking when the value isn't certain ---

@test "docker-safety-hook: 398 keep asking: variable reassigned before docker" {
  require_command jq
  expect_decision 'S=/tmp/scratch; S=/; docker run -v $S:/h img' ask "Privileged"
}

@test "docker-safety-hook: 398 keep asking: later assignment in the same statement wins" {
  require_command jq
  expect_decision 'S=/tmp/scratch S=/; docker run -v $S:/h img' ask "Privileged"
}

@test "docker-safety-hook: 398 keep asking: value built from another known value" {
  require_command jq
  expect_decision 'A=/; S=$A; docker run -v $S:/h img' ask "Privileged"
}

@test "docker-safety-hook: 398 keep asking: .. in a literal value" {
  require_command jq
  expect_decision 'S=/tmp/../; docker run -v $S:/h img' ask "Privileged"
}

@test "docker-safety-hook: 398 keep asking: append assignment" {
  require_command jq
  expect_decision 'S=/tmp; S+=/..; docker run -v $S:/h img' ask
}

@test "docker-safety-hook: 398 keep asking: value from command substitution" {
  require_command jq
  expect_decision 'S=$(pwd); docker run -v $S:/h img' ask "Can't tell which host path \`\$S\` mounts"
}

@test "docker-safety-hook: 398 keep asking: value from backticks" {
  require_command jq
  expect_decision 'S=`pwd`; docker run -v $S:/h img' ask
}

@test "docker-safety-hook: 398 keep asking: read" {
  require_command jq
  expect_decision 'S=/tmp/scratch; read -r S; docker run -v $S:/h img' ask
}

@test "docker-safety-hook: 398 keep asking: assignment inside a loop" {
  require_command jq
  expect_decision 'S=/tmp; for S in /; do docker run -v $S:/h img; done' ask
}

@test "docker-safety-hook: 398 keep asking: assignment after docker in a loop body" {
  require_command jq
  expect_decision 'S=/tmp; while :; do docker run -v $S:/h img; S=/; done' ask
}

@test "docker-safety-hook: 398 keep asking: assignment inside if" {
  require_command jq
  expect_decision 'S=/; if true; then S=/tmp; fi; docker run -v $S:/h img' ask
}

@test "docker-safety-hook: 398 keep asking: assignment in a function" {
  require_command jq
  expect_decision 'S=/; f() { S=/tmp; }; f; docker run -v $S:/h img' ask
}

@test "docker-safety-hook: 398 keep asking: assignment in a subshell" {
  require_command jq
  expect_decision 'S=/; (S=/tmp); docker run -v $S:/h img' ask
}

@test "docker-safety-hook: 398 keep asking: assignment in a pipeline" {
  require_command jq
  expect_decision 'S=/; S=/tmp | cat; docker run -v $S:/h img' ask
}

@test "docker-safety-hook: 398 keep asking: assignment that may not run (&&)" {
  require_command jq
  expect_decision 'S=/; false && S=/tmp; docker run -v $S:/h img' ask
}

@test "docker-safety-hook: 398 keep asking: assignment across a newline after &&" {
  require_command jq
  expect_decision 'S=/; false &&\nS=/tmp\ndocker run -v $S:/h img' ask
}

@test "docker-safety-hook: 398 keep asking: prefix assignment on docker itself" {
  require_command jq
  expect_decision 'S=/tmp docker run -v $S:/h img' ask
}

@test "docker-safety-hook: 398 keep asking: variable names are case sensitive" {
  require_command jq
  expect_decision 's=/tmp; S=/; docker run -v $S:/h img' ask "Privileged"
}

@test "docker-safety-hook: 398 keep asking: \$Sx is a different variable" {
  require_command jq
  expect_decision 'S=/tmp; docker run -v $Sx:/h img' ask
}

@test "docker-safety-hook: 398 keep asking: \${S:-/} operator" {
  require_command jq
  expect_decision 'docker run -v ${S:-/}:/h img' ask "Can't tell which host path \`\${S:-/}\` mounts"
}

@test "docker-safety-hook: 398 keep asking: eval" {
  require_command jq
  expect_decision 'S=/tmp; eval S=/; docker run -v $S:/h img' ask
}

@test "docker-safety-hook: 398 keep asking: source" {
  require_command jq
  expect_decision 'S=/tmp; source ./env.sh; docker run -v $S:/h img' ask
}

@test "docker-safety-hook: 398 keep asking: arithmetic assignment" {
  require_command jq
  expect_decision 'S=/tmp/a/b; ((S=0)); docker run -v $S/../..:/h img' ask
}

@test "docker-safety-hook: 398 keep asking: default assignment \${S:=/}" {
  require_command jq
  expect_decision 'unset S; : ${S:=/}; docker run -v $S:/h img' ask
}

@test "docker-safety-hook: 398 keep asking: unset" {
  require_command jq
  expect_decision 'S=/tmp; unset S; docker run -v $S/etc:/h img' ask
}

@test "docker-safety-hook: 398 keep asking: export of a new value" {
  require_command jq
  expect_decision 'S=/tmp; export S=/; docker run -v $S:/h img' ask "Privileged"
}

@test "docker-safety-hook: 398 keep asking: IFS change" {
  require_command jq
  expect_decision 'S=/tmp; IFS=/; docker run -v $S:/h img' ask
}

@test "docker-safety-hook: 398 keep asking: shell-managed variable" {
  require_command jq
  expect_decision 'RANDOM=/srv/x; docker run -v $RANDOM/..:/h img' ask
}

@test "docker-safety-hook: 398 keep asking: glob in a value" {
  require_command jq
  expect_decision 'S=/e*c; docker run -v $S:/h img' ask
}

@test "docker-safety-hook: 398 keep asking: assignment in a heredoc fed to bash" {
  require_command jq
  expect_decision "S=/; bash <<'EOF'\nS=/tmp\nEOF\ndocker run -v \$S:/h img" ask "Privileged"
}

@test "docker-safety-hook: 398 keep asking: assignment in heredoc data with a substitution" {
  require_command jq
  expect_decision 'S=/; cat <<EOF\nS=/tmp; $(date)\nEOF\ndocker run -v $S:/h img' ask "Privileged"
}

@test "docker-safety-hook: 398 keep asking: this shell's variables don't reach sh -c '...'" {
  require_command jq
  expect_decision "S=/tmp; sh -c 'docker run -v \$S:/h img'" ask
}

# --- Issue #398: cd ---

@test "docker-safety-hook: 398 cd: later cd to / wins" {
  require_command jq
  expect_decision 'cd /tmp; cd /; docker run -v .:/h img' ask "Privileged"
}

@test "docker-safety-hook: 398 cd: a cd that may fail checks the old dir too" {
  require_command jq
  expect_decision 'cd /nonexistent/a/b/c; docker run -v ../../../..:/h img' ask "Privileged"
}

@test "docker-safety-hook: 398 cd: cd || cd / checks both" {
  require_command jq
  expect_decision 'cd /tmp || cd /; docker run -v .:/h img' ask "Privileged"
}

@test "docker-safety-hook: 398 cd: cd - asks" {
  require_command jq
  expect_decision 'cd -; docker run -v .:/h img' ask "Can't tell which host path"
}

@test "docker-safety-hook: 398 cd: bare cd asks" {
  require_command jq
  expect_decision 'cd; docker run -v .:/h img' ask
}

@test "docker-safety-hook: 398 cd: cd to an unknown variable asks" {
  require_command jq
  expect_decision 'cd $X; docker run -v .:/h img' ask
}

@test "docker-safety-hook: 398 cd: relative cd asks" {
  require_command jq
  expect_decision 'cd ..; docker run -v ./x:/h img' ask
}

@test "docker-safety-hook: 398 cd: cd -P asks" {
  require_command jq
  expect_decision 'cd -P /tmp; docker run -v .:/h img' ask
}

@test "docker-safety-hook: 398 cd: pushd asks" {
  require_command jq
  expect_decision 'pushd /tmp; docker run -v ./x:/h img' ask
}

@test "docker-safety-hook: 398 cd: cd in a subshell asks" {
  require_command jq
  expect_decision '(cd /tmp); docker run -v ./x:/h img' ask
}

@test "docker-safety-hook: 398 cd: CDPATH change asks" {
  require_command jq
  expect_decision 'CDPATH=/; cd /tmp; docker run -v ./x:/h img' ask
}

@test "docker-safety-hook: 398 cd: \$PWD after a literal cd && resolves" {
  require_command jq
  expect_decision 'cd /home/user/project && S=$PWD/src && docker run -v $S:/s img' pass
}

@test "docker-safety-hook: 398 cd: cd with redirection is still literal" {
  require_command jq
  expect_decision 'cd /home/user/project 2>/dev/null && docker run -v ./x:/x img' pass
}

@test "docker-safety-hook: 398 cd: symlink to / as cd target asks" {
  require_command jq
  local link="$BATS_TEST_TMPDIR/rootlink"; ln -sfn / "$link"
  expect_decision "cd $link; docker run -v ./etc:/h img" ask "Privileged"
}

@test "docker-safety-hook: 398 cd: cd inside sh -c asks" {
  require_command jq
  expect_decision "bash -c 'cd / && docker run -v .:/h img'" ask
}

@test "docker-safety-hook: 398 cd: sudo -i runs docker in another dir" {
  require_command jq
  expect_decision 'sudo -i docker run -v .:/h img' ask
}

@test "docker-safety-hook: 398 cd: find -execdir runs docker in another dir" {
  require_command jq
  expect_decision 'find / -maxdepth 0 -execdir docker run -v .:/h img \;' ask
}

@test "docker-safety-hook: 398 cd: ssh runs quoted docker elsewhere" {
  require_command jq
  expect_decision "ssh root@host 'docker run -v .:/h img'" ask
}

@test "docker-safety-hook: 398 cd: compose run relative source asks" {
  require_command jq
  expect_decision 'docker compose --project-directory / run -v .:/h app' ask
}

# --- Issue #398: options after substitutions ---

@test "docker-safety-hook: 398 subst: nested substitution" {
  require_command jq
  expect_decision 'docker run --user $(id $(whoami) -u) -v /:/h img' ask "Privileged"
}

@test "docker-safety-hook: 398 subst: ) inside quotes in a substitution" {
  require_command jq
  expect_decision 'docker run --user "$(echo ")")" -v /:/h img' ask "Privileged"
}

@test "docker-safety-hook: 398 subst: ( inside quotes in a substitution" {
  require_command jq
  expect_decision "docker run --user \$(echo '(') -v /:/h img" ask "Privileged"
}

@test "docker-safety-hook: 398 subst: backticks inside double quotes" {
  require_command jq
  expect_decision 'docker run --user "`id -u`" -v /:/h img' ask "Privileged"
}

@test "docker-safety-hook: 398 subst: arithmetic expansion" {
  require_command jq
  expect_decision 'docker run --cpus $((1+2)) -v /:/h img' ask "Privileged"
}

@test "docker-safety-hook: 398 subst: substitution inside \${...}" {
  require_command jq
  expect_decision 'docker run --user ${X:-$(id -u)} -v /:/h img' ask "Privileged"
}

@test "docker-safety-hook: 398 subst: ) in a \${...} default" {
  require_command jq
  expect_decision 'docker run --user ${U:-)} --privileged img' ask "Privileged"
}

@test "docker-safety-hook: 398 subst: process substitution" {
  require_command jq
  expect_decision 'docker run --env-file <(env) -v /:/h img' ask "Privileged"
}

@test "docker-safety-hook: 398 subst: docker rm inside a run's arguments" {
  require_command jq
  expect_decision 'docker run --name $(docker rm x) img' ask "Destructive"
}

@test "docker-safety-hook: 398 subst: second docker command after a substitution" {
  require_command jq
  expect_decision 'docker run --name x img; docker run --user $(id -u) --privileged img' ask "Privileged"
}

@test "docker-safety-hook: 398 subst: comment with ) inside a substitution" {
  require_command jq
  expect_decision 'docker run --user $(id -u # )\n) --privileged img' ask "Privileged"
}

@test "docker-safety-hook: 398 subst: case inside a substitution asks" {
  require_command jq
  expect_decision 'docker run --user $(case x in x) echo 0;; esac) --privileged img' ask
}

@test "docker-safety-hook: 398 subst: heredoc inside a substitution" {
  require_command jq
  expect_decision 'docker run --user $(cat <<EOF\n0\nEOF\n) --privileged img' ask "Privileged"
}

@test "docker-safety-hook: 398 subst: unquoted empty substitution before a mount" {
  require_command jq
  expect_decision 'docker run -it --rm $(echo) -v /:/h img' ask
}

@test "docker-safety-hook: 398 subst: substitution in the subcommand slot" {
  require_command jq
  expect_decision 'docker $(echo run) --privileged img' ask
}

@test "docker-safety-hook: 398 subst: substitution in a security option value" {
  require_command jq
  expect_decision 'docker run --network=$(echo host) img' ask "Can't tell what"
}

@test "docker-safety-hook: 398 subst: allows --user \$(id -u) with a literal mount" {
  require_command jq
  expect_decision 'docker run --rm --user $(id -u):$(id -g) -v ./src:/src img' pass
}

# --- Issue #398: other gaps found while testing ---

@test "docker-safety-hook: 398 gap: redirection before a flag" {
  require_command jq
  expect_decision 'docker run 2>/dev/null --privileged img' ask "Privileged"
}

@test "docker-safety-hook: 398 gap: fd close before a flag" {
  require_command jq
  expect_decision 'docker run 2>&- --privileged img' ask "Privileged"
}

@test "docker-safety-hook: 398 gap: brace expansion into a flag" {
  require_command jq
  expect_decision 'docker run --{privileged,rm} img' ask
}

@test "docker-safety-hook: 398 gap: brace expansion in a value" {
  require_command jq
  expect_decision 'docker run -e {X=1,--privileged} img' ask
}

@test "docker-safety-hook: 398 gap: docker command from a variable" {
  require_command jq
  expect_decision 'X=docker; $X run --privileged img' ask "runs docker"
}

@test "docker-safety-hook: 398 gap: \$'eval' as a command" {
  require_command jq
  expect_decision "\$'eval' 'cd /'; docker run -v .:/h img" ask
}

@test "docker-safety-hook: 398 gap: --use-api-socket" {
  require_command jq
  expect_decision 'docker run --use-api-socket img' ask "Privileged"
}

@test "docker-safety-hook: 398 gap: docker.exe" {
  require_command jq
  expect_decision 'docker.exe run --privileged img' ask "Privileged"
}

@test "docker-safety-hook: 398 allows: quoted name containing a flag" {
  require_command jq
  expect_decision 'docker run --name "x --privileged" img' pass
}

@test "docker-safety-hook: 398 allows: apostrophe in a commit message before docker" {
  require_command jq
  expect_decision "git commit -m \"don't cd into it\" && docker run -v ./x:/x img" pass
}

@test "docker-safety-hook: 398 allows: \$(date) in nested quotes of sh -c" {
  require_command jq
  expect_decision 'sh -c "echo \\"$(date)\\" && docker run -v ./x:/x img"' pass
}

# --- #398 follow-up: expansions in name slots ---
# An expansion that can't be resolved where the image, container, service,
# subcommand or command name goes is not a prompt by itself. It asks only on
# evidence: a dangerous option or unresolvable mount after it, a known
# dangerous value, or substitution text that names a dangerous flag.

@test "docker-safety-hook: 398 follow-up: loop variable as container passes" {
  require_command jq
  expect_decision 'for c in app-1 db-1; do echo "== $c"; docker exec $c ls /data; done' pass
}

@test "docker-safety-hook: 398 follow-up: loop variable with exec -i passes" {
  require_command jq
  expect_decision 'for c in app-1 db-1; do docker exec -i $c psql -U app -d app -c "select 1"; done' pass
}

@test "docker-safety-hook: 398 follow-up: container from \$(docker ps) passes" {
  require_command jq
  expect_decision "c=\$(docker ps -q | head -1); docker exec \$c sh -c 'ps -eo pid'" pass
}

@test "docker-safety-hook: 398 follow-up: function argument as container passes" {
  require_command jq
  expect_decision 'q() { docker exec -i $1 sh -c "psql -U app"; }; q db-1' pass
}

@test "docker-safety-hook: 398 follow-up: partial expansion as container passes" {
  require_command jq
  expect_decision "docker exec app-\$id sh -c 'ls'" pass
}

@test "docker-safety-hook: 398 follow-up: substitution as container passes" {
  require_command jq
  expect_decision 'docker exec $(docker compose ps -q app) sh' pass
}

@test "docker-safety-hook: 398 follow-up: flags variable set in if, then container passes" {
  require_command jq
  expect_decision 'if [ -t 0 ]; then t=-it; else t=-i; fi; docker exec $t db-1 psql' pass
}

@test "docker-safety-hook: 398 follow-up: quoted image variable passes" {
  require_command jq
  expect_decision 'docker run --rm "$IMAGE"' pass
}

@test "docker-safety-hook: 398 follow-up: image variable with a command passes" {
  require_command jq
  expect_decision 'docker run --rm $IMAGE python x.py' pass
}

@test "docker-safety-hook: 398 follow-up: echo \"docker exit=\$?\" passes" {
  require_command jq
  expect_decision 'docker ps -a | head; echo "docker exit=$?"' pass
}

@test "docker-safety-hook: 398 follow-up: compose command in a variable passes" {
  require_command jq
  expect_decision 'C="docker compose -p demo -f a.yml"; $C --profile app up -d --wait' pass
}

@test "docker-safety-hook: 398 follow-up: psql command in a variable with quoted SQL passes" {
  require_command jq
  expect_decision "P=\"docker exec db-1 psql -U app\"; T=\$(\$P -tAc \"select 1\"); \$P -tAc \"select string_agg(column_name,',') from t where x='\$T'\"" pass
}

@test "docker-safety-hook: 398 follow-up: psql command in a variable in a loop passes" {
  require_command jq
  expect_decision 'P="docker exec db-1 psql -U app"; for d in a b; do $P -qc "drop database demo_$d"; done' pass
}

@test "docker-safety-hook: 398 follow-up: other tool in a variable with --docker passes" {
  require_command jq
  expect_decision 'A=/opt/tool/runner; $A run --docker --hours 1' pass
}

@test "docker-safety-hook: 398 follow-up: grep -v inside a container substitution passes" {
  require_command jq
  expect_decision 'docker exec $(docker ps -q | grep -v x) sh' pass
}

@test "docker-safety-hook: 398 follow-up: unknown subcommand with plain words passes" {
  require_command jq
  expect_decision 'docker $X c1' pass
}

@test "docker-safety-hook: 398 follow-up: accepted limit: unknown flags variable as image passes" {
  require_command jq
  expect_decision 'docker run $FLAGS img' pass
}

@test "docker-safety-hook: 398 follow-up: unknown image then root mount asks" {
  require_command jq
  expect_decision 'docker run $IMG -v /:/h img' ask "Privileged"
}

@test "docker-safety-hook: 398 follow-up: unknown substitution then --privileged asks" {
  require_command jq
  expect_decision 'docker run --rm $(echo x) --privileged img' ask "Privileged"
}

@test "docker-safety-hook: 398 follow-up: unknown image then unresolved mount asks" {
  require_command jq
  expect_decision 'docker run $IMG -v $X:/x img' ask "Can't tell which host path \`\$X\` mounts"
}

@test "docker-safety-hook: 398 follow-up: --privileged before unknown container asks" {
  require_command jq
  expect_decision 'docker exec --privileged $c sh' ask "Privileged"
}

@test "docker-safety-hook: 398 follow-up: unresolved mount before image variable asks" {
  require_command jq
  expect_decision 'docker run -v $X:/x "$IMAGE"' ask "Can't tell which host path \`\$X\` mounts"
}

@test "docker-safety-hook: 398 follow-up: unresolved --network value asks" {
  require_command jq
  expect_decision 'docker run --network $N img' ask "Can't tell what \`\$N\` expands to"
}

@test "docker-safety-hook: 398 follow-up: rm of a variable container asks" {
  require_command jq
  expect_decision 'docker rm $c' ask "Destructive"
}

@test "docker-safety-hook: 398 follow-up: kill of a substitution asks" {
  require_command jq
  expect_decision 'docker kill $(docker ps -q)' ask "Destructive"
}

@test "docker-safety-hook: 398 follow-up: known --privileged value as image asks" {
  require_command jq
  expect_decision 'F=--privileged; docker run $F img' ask "Can't tell what \`\$F\` expands to"
}

@test "docker-safety-hook: 398 follow-up: known -v /:/h value with a space asks" {
  require_command jq
  expect_decision 'F="-v /:/h"; docker run $F img' ask "Can't tell what \`\$F\` expands to"
}

@test "docker-safety-hook: 398 follow-up: known -v value then root path asks" {
  require_command jq
  expect_decision 'F=-v; docker run $F /:/h img' ask "Can't tell what \`\$F\` expands to"
}

@test "docker-safety-hook: 398 follow-up: unknown subcommand then --privileged asks" {
  require_command jq
  expect_decision 'docker $C --privileged img' ask "Privileged"
}

@test "docker-safety-hook: 398 follow-up: unknown subcommand then root mount asks" {
  require_command jq
  expect_decision 'docker $C -v /:/h img' ask "Privileged"
}

@test "docker-safety-hook: 398 follow-up: substitution naming a flag as subcommand asks" {
  require_command jq
  expect_decision 'docker $(echo --privileged) run img' ask "Can't tell what"
}

@test "docker-safety-hook: 398 follow-up: docker in a variable, multi-word value asks" {
  require_command jq
  expect_decision 'D="docker run --privileged"; $D img' ask
}

@test "docker-safety-hook: 398 follow-up: unknown command name then root mount asks" {
  require_command jq
  expect_decision '$D run -v /:/h img # docker' ask "runs docker"
}

@test "docker-safety-hook: 398 follow-up: expansion as a long option name asks" {
  require_command jq
  expect_decision 'docker run --$X img' ask "Can't tell what \`--\$X\` expands to"
}

@test "docker-safety-hook: 398 follow-up: expansion as a short option name asks" {
  require_command jq
  expect_decision 'docker run -$X img' ask "Can't tell what \`-\$X\` expands to"
}

@test "docker-safety-hook: 398 follow-up: \${X:---privileged} as image asks" {
  require_command jq
  expect_decision 'docker run ${X:---privileged} img' ask "Can't tell what"
}

@test "docker-safety-hook: 398 follow-up: substitution text with -v and a mount asks" {
  require_command jq
  expect_decision 'docker run $(echo -v /:/h) img' ask "Can't tell what"
}

@test "docker-safety-hook: 398 follow-up: echoed docker command piped to sh asks" {
  require_command jq
  expect_decision 'echo "docker run -v /:/h img" | sh' ask "Privileged"
}

@test "docker-safety-hook: 398 follow-up: substitution ending in -v before a root path asks" {
  require_command jq
  expect_decision 'docker run $(echo -v) /:/h img' ask "Can't tell what"
}

@test "docker-safety-hook: 398 follow-up: literal option variable used in a loop asks" {
  require_command jq
  expect_decision 'F="-v /:/h"; for x in 1; do docker run $F img; done' ask "Can't tell what \`\$F\` expands to"
}
