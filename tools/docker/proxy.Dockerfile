FROM node:24-bookworm-slim AS build

RUN apt-get update && apt-get install -y --no-install-recommends ca-certificates g++ make python3 \
    && npm_config_nodedir=/usr/local npm install -g \
      cli-openai-proxy@0.4.0 @openai/codex@0.174.0 @anthropic-ai/claude-code@2.1.337

FROM node:24-bookworm-slim

RUN apt-get update && apt-get install -y --no-install-recommends ca-certificates git \
    && rm -rf /var/lib/apt/lists/* \
    && install -d -o node -g node -m 0700 /gateway

COPY --from=build /usr/local/lib/node_modules/ /usr/local/lib/node_modules/
RUN ln -s ../lib/node_modules/@openai/codex/bin/codex.js /usr/local/bin/codex \
    && ln -s ../lib/node_modules/@anthropic-ai/claude-code/bin/claude.exe /usr/local/bin/claude
COPY proxy-entrypoint.mjs /usr/local/bin/proxy-entrypoint.mjs

USER node
WORKDIR /home/node
CMD ["node", "/usr/local/bin/proxy-entrypoint.mjs"]
