#!/usr/bin/env bash
set -euo pipefail

# Packages Pulsee into a signed macOS .app bundle from a SwiftPM release build.
# Signing (even ad-hoc "-") is required on macOS 14.2+ because unsigned binaries
# receive zero-filled buffers from Core Audio Process Taps.

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP_DIR="${ROOT_DIR}/build/Pulsee.app"
STAGING_ONLY=false

while [[ $# -gt 0 ]]; do
    case "$1" in
        --staging-only)
            STAGING_ONLY=true
            shift
            ;;
        --output)
            if [[ $# -lt 2 ]]; then
                echo "error: --output requires a path argument" >&2
                exit 1
            fi
            APP_DIR="$2"
            shift 2
            ;;
        *)
            echo "error: unknown argument '$1'" >&2
            echo "usage: $0 [--staging-only] [--output <path/to/Pulsee.app>]" >&2
            exit 1
            ;;
    esac
done

STAGING_DIR="${APP_DIR}.staging"
CONTENTS_DIR="${STAGING_DIR}/Contents"
MACOS_DIR="${CONTENTS_DIR}/MacOS"
FRAMEWORKS_DIR="${CONTENTS_DIR}/Frameworks"
RESOURCES_DIR="${CONTENTS_DIR}/Resources"
ENTITLEMENTS="${ROOT_DIR}/Pulsee/Resources/Pulsee.entitlements"
INFO_PLIST="${ROOT_DIR}/Pulsee/Resources/Info.plist"
LOCAL_CERT_NAME="Pulsee Local Dev"
EXPLICIT_SIGN_IDENTITY="${SIGN_IDENTITY:-}"

ensure_local_signing_identity() {
    if [[ -n "${EXPLICIT_SIGN_IDENTITY}" ]]; then
        SIGN_IDENTITY="${EXPLICIT_SIGN_IDENTITY}"
        return
    fi

    SIGN_IDENTITY="-"
    local login_keychain="${HOME}/Library/Keychains/login.keychain-db"

    if [[ -n "${CI:-}" ]] || [[ ! -x /usr/bin/openssl ]] || [[ ! -x /usr/bin/security ]] || [[ ! -f "${login_keychain}" ]]; then
        return
    fi

    if security find-identity -p codesigning "${login_keychain}" 2>/dev/null | grep -q "\"${LOCAL_CERT_NAME}\""; then
        SIGN_IDENTITY="${LOCAL_CERT_NAME}"
        return
    fi

    echo "==> Creating persistent local code-signing certificate '${LOCAL_CERT_NAME}' (keeps macOS permissions across updates)..."
    local tmp_dir
    tmp_dir="$(mktemp -d)"
    trap 'rm -rf "${tmp_dir}"' RETURN

    cat > "${tmp_dir}/openssl.cnf" <<EOF
[req]
distinguished_name = dn
x509_extensions = codesign
prompt = no

[dn]
CN = ${LOCAL_CERT_NAME}

[codesign]
keyUsage = critical, digitalSignature
extendedKeyUsage = critical, codeSigning
basicConstraints = critical, CA:false
EOF

    if /usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -days 3650 \
        -keyout "${tmp_dir}/key.pem" \
        -out "${tmp_dir}/cert.pem" \
        -config "${tmp_dir}/openssl.cnf" >/dev/null 2>&1 \
        && /usr/bin/openssl pkcs12 -export \
            -inkey "${tmp_dir}/key.pem" \
            -in "${tmp_dir}/cert.pem" \
            -out "${tmp_dir}/cert.p12" \
            -passout pass:pulsee >/dev/null 2>&1; then
        security import "${tmp_dir}/cert.p12" -k "${login_keychain}" -P "pulsee" -T /usr/bin/codesign -A >/dev/null 2>&1 || true
    fi

    if security find-identity -p codesigning "${login_keychain}" 2>/dev/null | grep -q "\"${LOCAL_CERT_NAME}\""; then
        SIGN_IDENTITY="${LOCAL_CERT_NAME}"
    else
        echo "warning: could not configure '${LOCAL_CERT_NAME}' in Keychain; falling back to ad-hoc signing ('-')." >&2
        SIGN_IDENTITY="-"
    fi
}

sign_bundle() {
    local identity="$1"
    echo "==> Signing ${STAGING_DIR} with identity '${identity}'..."
    if [[ -d "${FRAMEWORKS_DIR}/whisper.framework" ]]; then
        codesign --force --sign "${identity}" "${FRAMEWORKS_DIR}/whisper.framework" || return 1
    fi
    if [[ -d "${FRAMEWORKS_DIR}/llama.framework" ]]; then
        codesign --force --sign "${identity}" "${FRAMEWORKS_DIR}/llama.framework" || return 1
    fi
    codesign --force --deep --entitlements "${ENTITLEMENTS}" --sign "${identity}" "${STAGING_DIR}" || return 1
    echo "==> Verifying signature..."
    codesign --verify --deep --strict --verbose=2 "${STAGING_DIR}" || return 1
}

cd "${ROOT_DIR}"

echo "==> Building Pulsee (release)..."
swift build -c release

BIN_DIR="$(swift build -c release --show-bin-path)"
BINARY="${BIN_DIR}/Pulsee"

if [[ ! -f "${BINARY}" ]]; then
    echo "error: built binary not found at ${BINARY}" >&2
    exit 1
fi

echo "==> Assembling ${STAGING_DIR}..."
mkdir -p "$(dirname "${STAGING_DIR}")"
rm -rf "${STAGING_DIR}"
mkdir -p "${MACOS_DIR}" "${FRAMEWORKS_DIR}" "${RESOURCES_DIR}"

cp "${BINARY}" "${MACOS_DIR}/Pulsee"
chmod +x "${MACOS_DIR}/Pulsee"
cp "${INFO_PLIST}" "${CONTENTS_DIR}/Info.plist"

# Stamp Git commit, build number, and local source path before signing so the code signature seals Info.plist.
if command -v plutil >/dev/null 2>&1; then
    plutil -replace PulseeSourceRepoPath -string "${ROOT_DIR}" "${CONTENTS_DIR}/Info.plist"
    BUILD_NUMBER=""
    if git -C "${ROOT_DIR}" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
        GIT_COMMIT="$(git -C "${ROOT_DIR}" rev-parse HEAD 2>/dev/null || true)"
        GIT_SHORT_COMMIT="$(git -C "${ROOT_DIR}" rev-parse --short HEAD 2>/dev/null || true)"
        BUILD_NUMBER="$(git -C "${ROOT_DIR}" rev-list --count HEAD 2>/dev/null || true)"
        if [[ -n "${GIT_COMMIT}" ]]; then
            plutil -replace PulseeGitCommit -string "${GIT_COMMIT}" "${CONTENTS_DIR}/Info.plist"
        fi
        if [[ -n "${GIT_SHORT_COMMIT}" ]]; then
            plutil -replace PulseeGitShortCommit -string "${GIT_SHORT_COMMIT}" "${CONTENTS_DIR}/Info.plist"
        fi
    fi
    if [[ -z "${BUILD_NUMBER}" ]]; then
        BUILD_NUMBER="$(date +%s)"
    fi
    plutil -replace CFBundleVersion -string "${BUILD_NUMBER}" "${CONTENTS_DIR}/Info.plist"
fi

# Bundle official macOS AppIcon.icns (and AppIcon.png for in-app/runtime brand rendering).
if command -v iconutil >/dev/null 2>&1 && [[ -d "${ROOT_DIR}/Pulsee/Resources/AppIcon.iconset" ]]; then
    echo "==> Compiling AppIcon.icns via iconutil..."
    iconutil -c icns "${ROOT_DIR}/Pulsee/Resources/AppIcon.iconset" -o "${RESOURCES_DIR}/AppIcon.icns"
elif [[ -f "${ROOT_DIR}/Pulsee/Resources/AppIcon.icns" ]]; then
    echo "==> Copying prebuilt AppIcon.icns..."
    cp "${ROOT_DIR}/Pulsee/Resources/AppIcon.icns" "${RESOURCES_DIR}/AppIcon.icns"
fi
if [[ -f "${ROOT_DIR}/Pulsee/Resources/AppIcon.png" ]]; then
    cp "${ROOT_DIR}/Pulsee/Resources/AppIcon.png" "${RESOURCES_DIR}/AppIcon.png"
fi

# Compile Assets.car when actool is available; otherwise drop CFBundleIconName so AppIcon.icns is used cleanly.
if command -v xcrun >/dev/null 2>&1 && [[ -d "${ROOT_DIR}/Pulsee/Resources/Assets.xcassets" ]]; then
    ACTOOL_PLIST="$(mktemp)"
    echo "==> Compiling Assets.car via actool..."
    xcrun actool "${ROOT_DIR}/Pulsee/Resources/Assets.xcassets" \
        --compile "${RESOURCES_DIR}" \
        --platform macosx \
        --minimum-deployment-target 13.0 \
        --app-icon AppIcon \
        --output-partial-info-plist "${ACTOOL_PLIST}" >/dev/null 2>&1 || true
    rm -f "${ACTOOL_PLIST}"
fi
if [[ ! -f "${RESOURCES_DIR}/Assets.car" ]] && command -v plutil >/dev/null 2>&1; then
    plutil -remove CFBundleIconName "${CONTENTS_DIR}/Info.plist" >/dev/null 2>&1 || true
fi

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

ensure_local_signing_identity
if ! sign_bundle "${SIGN_IDENTITY}"; then
    if [[ "${SIGN_IDENTITY}" != "-" ]] && [[ -z "${EXPLICIT_SIGN_IDENTITY}" ]]; then
        echo "warning: signing with '${SIGN_IDENTITY}' failed; retrying with ad-hoc signing ('-')." >&2
        sign_bundle "-"
    else
        exit 1
    fi
fi

if [[ "${STAGING_ONLY}" == "true" ]]; then
    echo "==> Staged build ready: ${STAGING_DIR}"
else
    rm -rf "${APP_DIR}"
    mv "${STAGING_DIR}" "${APP_DIR}"
    touch "${APP_DIR}"
    LSREGISTER="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
    if [[ -x "${LSREGISTER}" ]]; then
        "${LSREGISTER}" -f "${APP_DIR}" >/dev/null 2>&1 || true
    fi
    echo "==> Done: ${APP_DIR}"
fi
