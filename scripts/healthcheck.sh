#!/bin/sh
# Container healthcheck.
#
# Since Hermes v1.0.0 the gateway serves the web UI on its own listener, at
# webapp.host/webapp.port from config.yaml -- 0.0.0.0:9119 in this stack (see
# `make webapp`). Its /api/health is on the sign-in gate's public allowlist,
# so it answers 200 without credentials, and only once the gateway is up and
# serving. `curl -f` is therefore safe here: anything but a 2xx is a failure.
#
# With the webapp block missing or invalid, the gateway binds a random
# loopback port instead and this probe fails. That is deliberate: in this
# stack an unreachable web UI is a broken deployment, not an optional one.
set -eu

# Loopback rather than the bind address: the healthcheck runs inside the
# container's own netns, and 0.0.0.0 is not a valid destination address.
curl --fail --silent --show-error --output /dev/null --max-time 4 \
    "http://127.0.0.1:9119/api/health" || exit 1
