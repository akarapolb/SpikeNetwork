FROM node:22-alpine
WORKDIR /app
RUN mkdir -p /data && chown node:node /data
COPY --chown=node:node server.mjs ./
USER node
EXPOSE 8790
ENV PORT=8790
CMD ["node", "server.mjs"]
