FROM oven/bun:1.3.10-slim

WORKDIR /app
COPY package.json ./
COPY src ./src

ENV NODE_ENV=production PORT=8787 ERA_DATA_DIR=/data
RUN mkdir /data && chown bun:bun /data
VOLUME /data
USER bun
EXPOSE 8787

HEALTHCHECK --interval=30s --timeout=5s --start-period=5s \
  CMD ["bun", "-e", "process.exit((await fetch(`http://127.0.0.1:${process.env.PORT}/healthz`)).ok ? 0 : 1)"]

# Run bun directly: it must be the process that receives SIGTERM.
CMD ["bun", "src/main.ts"]
