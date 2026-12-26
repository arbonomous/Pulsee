#!/usr/bin/env bash
set -euo pipefail

# Packages Pulsee into a signed macOS .app bundle from a SwiftPM release build.
# Signing (even ad-hoc "-") is required on macOS 14.2+ because unsigned binaries
# receive zero-filled buffers from Core Audio Process Taps.

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP_DIR="${ROOT_DIR}/build/Pulsee.app"
CONTENTS_DIR="${APP_DIR}/Contents"
MACOS_DIR="${CONTENTS_DIR}/MacOS"
FRAMEWORKS_DIR="${CONTENTS_DIR}/Frameworks"
RESOURCES_DIR="${CONTENTS_DIR}/Resources"
ENTITLEMENTS="${ROOT_DIR}/Pulsee/Resources/Pulsee.entitlements"
INFO_PLIST="${ROOT_DIR}/Pulsee/Resources/Info.plist"
SIGN_IDENTITY="${SIGN_IDENTITY:--}"

cd "${ROOT_DIR}"

echo "==> Building Pulsee (release)..."
swift build -c release

BIN_DIR="$(swift build -c release --show-bin-path)"
BINARY="${BIN_DIR}/Pulsee"

if [[ ! -f "${BINARY}" ]]; then
    echo "error: built binary not found at ${BINARY}" >&2
    exit 1
fi

echo "==> Assembling ${APP_DIR}..."
rm -rf "${APP_DIR}"
mkdir -p "${MACOS_DIR}" "${FRAMEWORKS_DIR}" "${RESOURCES_DIR}"

cp "${BINARY}" "${MACOS_DIR}/Pulsee"
chmod +x "${MACOS_DIR}/Pulsee"
cp "${INFO_PLIST}" "${CONTENTS_DIR}/Info.plist"

# Copy embedded whisper.framework and llama.framework slices for macOS.
copy_framework() {
    local fw_name="$1"
    local found_fw=""

    if [[ -d "${BIN_DIR}/PackageFrameworks/${fw_name}.framework" ]]; then
        found_fw="${BIN_DIR}/PackageFrameworks/${fw_name}.framework"
    fi

    if [[ -z "${found_fw}" ]]; then
        while IFS= read -r candidate; do
            if [[ -d "${candidate}" ]]; then
                found_fw="${candidate}"
                break
            fi
        done < <(find "${BIN_DIR}" "${ROOT_DIR}/.build" -type d -maxdepth 10 -path "*macos*${fw_name}.framework" 2>/dev/null || true)
    fi

    if [[ -z "${found_fw}" ]]; then
        while IFS= read -r candidate; do
            if [[ -d "${candidate}" ]]; then
                found_fw="${candidate}"
                break
            fi
        done < <(find "${BIN_DIR}" "${ROOT_DIR}/.build" -type d -maxdepth 10 -name "${fw_name}.framework" 2>/dev/null || true)
    fi

    if [[ -n "${found_fw}" ]]; then
        echo "==> Embedding ${fw_name}.framework from ${found_fw}"
        ditto "${found_fw}" "${FRAMEWORKS_DIR}/${fw_name}.framework"
    else
        echo "warning: ${fw_name}.framework not found in ${BIN_DIR} or .build; ensure dynamic linkage resolves." >&2
    fi
}

copy_framework "whisper"
copy_framework "llama"

# Ensure @executable_path/../Frameworks is in rpath (ignore error if already present).
if ! otool -l "${MACOS_DIR}/Pulsee" | grep -q "@executable_path/../Frameworks"; then
    install_name_tool -add_rpath "@executable_path/../Frameworks" "${MACOS_DIR}/Pulsee"
fi

echo "==> Signing ${APP_DIR} with identity '${SIGN_IDENTITY}'..."
if [[ -d "${FRAMEWORKS_DIR}/whisper.framework" ]]; then
    codesign --force --sign "${SIGN_IDENTITY}" "${FRAMEWORKS_DIR}/whisper.framework"
fi
if [[ -d "${FRAMEWORKS_DIR}/llama.framework" ]]; then
    codesign --force --sign "${SIGN_IDENTITY}" "${FRAMEWORKS_DIR}/llama.framework"
fi
codesign --force --deep --entitlements "${ENTITLEMENTS}" --sign "${SIGN_IDENTITY}" "${APP_DIR}"

echo "==> Verifying signature..."
codesign --verify --deep --strict --verbose=2 "${APP_DIR}"

echo "==> Done: ${APP_DIR}"
