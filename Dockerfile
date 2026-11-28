FROM node:22-bookworm-slim AS base
RUN apt-get update -y \
  && apt-get install -y --no-install-recommends openssl ca-certificates \
  && rm -rf /var/lib/apt/lists/*

FROM base AS deps
WORKDIR /app
COPY package.json package-lock.json ./
RUN npm ci

FROM deps AS builder
WORKDIR /app
COPY . .
# Build-time only. The runner rejects this placeholder before it serves traffic.
ARG DATABASE_URL=postgresql://librevs:librevs@localhost:5432/librevs?schema=public
ENV DATABASE_URL=${DATABASE_URL}
ENV BETTER_AUTH_SECRET=docker-build-placeholder-secret-32chars-min
ENV BETTER_AUTH_URL=http://localhost:3000
ENV NEXT_TELEMETRY_DISABLED=1
RUN npx prisma generate \
  && npm run build \
  && node scripts/bundle-provision.mjs

# Packages the Next.js standalone trace does not keep as real node_modules:
# Prisma migrate (CLI, config loader, dotenv) and the provisioning script,
# which loads Better Auth at runtime. The application server bundles those.
FROM deps AS migrate-deps
WORKDIR /app
RUN node -e 'const fs=require("fs");const path=require("path");const seen=new Set();function walk(name){if(!name||seen.has(name))return;const dir=path.join("node_modules",...name.split("/"));if(!fs.existsSync(path.join(dir,"package.json")))return;seen.add(name);const pkg=JSON.parse(fs.readFileSync(path.join(dir,"package.json"),"utf8"));for(const dep of Object.keys(Object.assign({},pkg.dependencies,pkg.optionalDependencies)))walk(dep);}for(const root of ["prisma","dotenv","better-auth"])walk(root);const dest="/opt/migrate/node_modules";for(const name of seen){const from=path.join("node_modules",...name.split("/"));const to=path.join(dest,...name.split("/"));fs.mkdirSync(path.dirname(to),{recursive:true});fs.cpSync(from,to,{recursive:true,dereference:true});}console.log("runtime packages",seen.size);'

FROM base AS runner
WORKDIR /app
ENV NODE_ENV=production
ENV NEXT_TELEMETRY_DISABLED=1
ENV PORT=3000
ENV HOSTNAME=0.0.0.0

RUN groupadd --gid 1001 librevs \
  && useradd --uid 1001 --gid librevs --home-dir /app --shell /usr/sbin/nologin librevs

COPY --from=builder --chown=librevs:librevs /app/.next/standalone ./
COPY --from=builder --chown=librevs:librevs /app/.next/static ./.next/static
COPY --from=builder --chown=librevs:librevs /app/public ./public
COPY --from=builder --chown=librevs:librevs /app/assets/fonts ./assets/fonts
COPY --from=builder --chown=librevs:librevs /app/prisma ./prisma
COPY --from=builder --chown=librevs:librevs /app/prisma.config.ts ./prisma.config.ts
COPY --from=builder --chown=librevs:librevs /app/package.json ./package.json
COPY --from=builder --chown=librevs:librevs /app/docker/provision-auth-user.cjs ./provision-auth-user.cjs
COPY --from=migrate-deps --chown=librevs:librevs /opt/migrate/node_modules ./node_modules
COPY --from=builder --chown=librevs:librevs /app/node_modules/.prisma ./node_modules/.prisma
COPY --from=builder --chown=librevs:librevs /app/node_modules/@prisma/client ./node_modules/@prisma/client
COPY --chmod=755 --chown=librevs:librevs scripts/docker-entrypoint.sh /entrypoint.sh
RUN chown librevs:librevs /app

USER librevs
EXPOSE 3000
ENTRYPOINT ["/entrypoint.sh"]
CMD ["node", "server.js"]
