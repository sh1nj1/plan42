FROM node:24-bookworm-slim AS build

RUN apt-get update && apt-get install -y --no-install-recommends ca-certificates g++ make python3 \
    && npm_config_nodedir=/usr/local npm install -g \
      cli-openai-proxy @openai/codex @anthropic-ai/claude-code \
    && mkdir -p /cli-bin \
    && cp -P /usr/local/bin/codex /usr/local/bin/claude /cli-bin/

FROM node:24-bookworm-slim

RUN apt-get update && apt-get install -y --no-install-recommends ca-certificates git \
    && rm -rf /var/lib/apt/lists/* \
    && install -d -o node -g node -m 0700 /gateway

COPY --from=build /usr/local/lib/node_modules/ /usr/local/lib/node_modules/
COPY --from=build /cli-bin/ /usr/local/bin/
COPY proxy-entrypoint.mjs /usr/local/bin/proxy-entrypoint.mjs

USER node
WORKDIR /home/node
CMD ["node", "/usr/local/bin/proxy-entrypoint.mjs"]
