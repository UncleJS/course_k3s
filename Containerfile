# SPDX-License-Identifier: CC-BY-NC-SA-4.0
# Copyright (C) 2026 UncleJS
# Keep in step with BASE_IMAGE in scripts/common.sh. scripts/build.sh builds
# FROM a local name for this image (podman build --from), so the build's
# working containers can be traced back to this repo.
FROM docker.io/library/alpine:3.25

# Every layer after this one carries the repo label, so scripts/uninstall.sh
# can find this repo's build cache. Keep this line exactly as it is:
# scripts/build.sh replaces the value with course_k3s-job-<slug> for a JOB
# build. The value is in the instruction text (not a build arg) because the
# build cache ignores build-arg values here: with an ARG, a JOB build would
# reuse the main checkout's layers, labelled for the main checkout.
LABEL io.unclejs.repo="course_k3s"

ARG KUBECONFORM_VERSION=0.8.0
ARG HELM_VERSION=4.3.2
# Set by podman build from --platform / --arch (defaults to the host arch).
ARG TARGETARCH
# Pinned sha256 checksums per architecture (amd64 and arm64 are supported).
# Update them together with the versions above:
#   kubeconform: CHECKSUMS file of the GitHub release
#   helm:        https://get.helm.sh/helm-v<version>-linux-<arch>.tar.gz.sha256sum
ARG KUBECONFORM_SHA256_AMD64=9bc2bffbf71f261128533edaf912153948b7ff238f9a531ae6d34466ec287883
ARG KUBECONFORM_SHA256_ARM64=1f53fc8e81258197a35e8603054162a5af1de8c5af13746c71ab680d9534ed87
ARG HELM_SHA256_AMD64=d1c0278d46beab79582d7e50f5b3dc206944ba8e577cde618513fd07daa53983
ARG HELM_SHA256_ARM64=df31cb61680ef728f82c770e5280dd565617bee6b039d37e85c677288be4bbb0

RUN set -eu \
 && apk add --no-cache bash shellcheck yamllint python3 git curl ca-certificates tar \
 && arch="${TARGETARCH:-$(apk --print-arch)}" \
 && case "$arch" in \
      amd64|x86_64)  arch=amd64; kc_sha="$KUBECONFORM_SHA256_AMD64"; helm_sha="$HELM_SHA256_AMD64" ;; \
      arm64|aarch64) arch=arm64; kc_sha="$KUBECONFORM_SHA256_ARM64"; helm_sha="$HELM_SHA256_ARM64" ;; \
      *) echo "unsupported architecture: $arch (amd64 and arm64 only)" >&2; exit 1 ;; \
    esac \
 && cd /tmp \
 && kc_tgz="kubeconform-linux-${arch}.tar.gz" \
 && curl -fsSLO "https://github.com/yannh/kubeconform/releases/download/v${KUBECONFORM_VERSION}/${kc_tgz}" \
 && echo "${kc_sha}  ${kc_tgz}" | sha256sum -c - \
 && tar -xzf "$kc_tgz" -C /usr/local/bin kubeconform \
 && helm_tgz="helm-v${HELM_VERSION}-linux-${arch}.tar.gz" \
 && curl -fsSLO "https://get.helm.sh/${helm_tgz}" \
 && echo "${helm_sha}  ${helm_tgz}" | sha256sum -c - \
 && tar -xzf "$helm_tgz" -C /tmp "linux-${arch}/helm" \
 && mv "/tmp/linux-${arch}/helm" /usr/local/bin/helm \
 && rm -rf /tmp/* \
 && adduser -D -u 10001 lint \
 && mkdir -p /cache /course && chown lint:lint /cache /course

COPY --chown=lint:lint . /course
WORKDIR /course
USER lint
ENV HOME=/home/lint
ENTRYPOINT ["/bin/bash", "/course/lint/run-all.sh"]
