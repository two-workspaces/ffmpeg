# The API and its worker: upstream's standalone image, pinned to a release. The wrapper adds
# a start script (thread count, worker concurrency and upload limit from the memory limit, a
# generated token when none is set, a notice page instead of a crash loop), a preload that
# enforces the upload limit, and a small shim in front of ffmpeg that applies the thread
# count. The real binary moves to /usr/local/libexec.
FROM ghcr.io/crisog/ffmpeg-rest-standalone:1.2.0

USER root
RUN mkdir -p /usr/local/libexec && mv /usr/local/bin/ffmpeg /usr/local/libexec/ffmpeg
# The job queue runs inside this container (see railway-entrypoint.sh for why). apk does not
# work in the upstream image, so the two Redis programs come from the official image, with
# the one library they need that is not already here.
COPY --from=redis:8.12.0-alpine /usr/local/bin/redis-server /usr/local/bin/redis-cli /usr/local/bin/
COPY --from=redis:8.12.0-alpine /usr/lib/libzstd.so.1* /usr/lib/
COPY --chmod=0755 ffmpeg-shim /usr/local/bin/ffmpeg
COPY --chmod=0755 railway-entrypoint.sh /usr/local/bin/railway-entrypoint.sh
COPY --chmod=0644 railway-notice.mjs railway-limit.mjs /app/

USER nodejs
WORKDIR /app
ENTRYPOINT ["/usr/local/bin/railway-entrypoint.sh"]
CMD []
