# rx box: a long-running Linux machine your laptop sends heavy commands to.
# No credentials live here: no GitHub token, no Railway token, no secrets.
# Your laptop pushes code over SSH and signs/pushes commits itself.
FROM ubuntu:24.04

ENV DEBIAN_FRONTEND=noninteractive \
    LANG=C.UTF-8 \
    MISE_DATA_DIR=/opt/mise \
    MISE_YES=1 \
    PATH=/opt/mise/shims:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin

# Ubuntu's mirrors sometimes 404 a package mid-sync: retry the whole step.
RUN ok=0; for i in 1 2 3; do \
      if apt-get update && apt-get install -y --no-install-recommends \
           ca-certificates curl git rsync build-essential python3 unzip xz-utils \
           jq procps less tini util-linux perl; then ok=1; break; fi; \
      sleep 20; \
    done; [ "$ok" = 1 ] && rm -rf /var/lib/apt/lists/*

# Node and pnpm the same way a laptop gets them: mise + corepack.
RUN curl -fsSL https://mise.run | MISE_INSTALL_PATH=/usr/local/bin/mise sh \
 && mise use -g node@22.23.4 \
 && mise exec node@22.23.4 -- corepack enable \
 && mise reshim

# rx mirrors each checkout at the same absolute path it has on your machine
# (/Users/you/..., /home/you/...), creating folders as it needs them.
WORKDIR /root
CMD ["tini", "--", "sleep", "infinity"]
