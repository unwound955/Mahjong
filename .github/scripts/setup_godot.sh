#!/usr/bin/env bash
# Download Godot 4.7.2 Linux editor and (optionally) export templates for CI.
set -euo pipefail

GODOT_VERSION="4.7.2"
GODOT_CHANNEL="stable"
WITH_TEMPLATES="0"
if [[ "${1:-}" == "--with-templates" ]]; then
  WITH_TEMPLATES="1"
fi

BASE_URL="https://github.com/godotengine/godot-builds/releases/download/${GODOT_VERSION}-${GODOT_CHANNEL}"
CACHE_DIR="${HOME}/.cache/godot-ci"
mkdir -p "${CACHE_DIR}"

GODOT_BIN="${CACHE_DIR}/godot"
if [[ ! -x "${GODOT_BIN}" ]]; then
  ZIP="${CACHE_DIR}/Godot_v${GODOT_VERSION}-${GODOT_CHANNEL}_linux.x86_64.zip"
  echo "Downloading Godot ${GODOT_VERSION}-${GODOT_CHANNEL}..."
  curl -fsSL --retry 3 --retry-delay 2 -o "${ZIP}" \
    "${BASE_URL}/Godot_v${GODOT_VERSION}-${GODOT_CHANNEL}_linux.x86_64.zip"
  unzip -q -o "${ZIP}" -d "${CACHE_DIR}"
  mv "${CACHE_DIR}/Godot_v${GODOT_VERSION}-${GODOT_CHANNEL}_linux.x86_64" "${GODOT_BIN}"
  chmod +x "${GODOT_BIN}"
fi

TEMPLATE_DIR="${HOME}/.local/share/godot/export_templates/${GODOT_VERSION}.${GODOT_CHANNEL}"
if [[ "${WITH_TEMPLATES}" == "1" && ! -f "${TEMPLATE_DIR}/.ci_ready" ]]; then
  mkdir -p "${TEMPLATE_DIR}"
  TPZ="${CACHE_DIR}/Godot_v${GODOT_VERSION}-${GODOT_CHANNEL}_export_templates.tpz"
  if [[ ! -f "${TPZ}" ]]; then
    echo "Downloading Godot ${GODOT_VERSION}-${GODOT_CHANNEL} export templates..."
    curl -fsSL --retry 3 --retry-delay 2 -o "${TPZ}" \
      "${BASE_URL}/Godot_v${GODOT_VERSION}-${GODOT_CHANNEL}_export_templates.tpz"
  fi
  EXTRACT="${CACHE_DIR}/templates_extract"
  rm -rf "${EXTRACT}"
  mkdir -p "${EXTRACT}"
  unzip -q -o "${TPZ}" -d "${EXTRACT}"
  cp -a "${EXTRACT}/templates/." "${TEMPLATE_DIR}/"
  rm -rf "${EXTRACT}"
  touch "${TEMPLATE_DIR}/.ci_ready"
fi

echo "Godot binary: ${GODOT_BIN} ($("${GODOT_BIN}" --version))"
if [[ -n "${GITHUB_ENV:-}" ]]; then
  echo "GODOT_BIN=${GODOT_BIN}" >> "${GITHUB_ENV}"
  echo "GODOT_TEMPLATE_DIR=${TEMPLATE_DIR}" >> "${GITHUB_ENV}"
fi