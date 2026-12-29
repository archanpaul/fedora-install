#!/usr/bin/env bash
# fedora-post_install.sh

# Prompt the user for input
read -p "Do you want to continue? (y/n): " response
# Convert response to lowercase and check if it's 'y' or 'yes'
if [[ "${response,,}" != "y" && "${response,,}" != "yes" ]]; then
    echo "Exiting..."
    exit 1
fi

CACHE=`pwd`/cache
HOSTNAME="arpo"

mkdir -p ${CACHE}

# download URL DEST
# Skips if DEST already exists. Otherwise downloads into DEST.part and renames
# it only on success, so an interrupted download is resumed on the next run
# instead of being treated as complete.
function download() {
    local url="$1" dest="$2"
    [ -f "${dest}" ] && return 0
    if [ -z "${url}" ]; then
        echo "error: no download URL for ${dest}" >&2
        return 1
    fi
    wget -c -q --show-progress --inet4-only --tries=20 --waitretry=5 --retry-connrefused "${url}" -O "${dest}.part" \
        && mv "${dest}.part" "${dest}"
}

# page_sha256 PAGE FILENAME
# Prints the SHA-256 that a download page lists right after FILENAME.
function page_sha256() {
    tr '\n' ' ' <<<"$1" | grep -oE "$2.{0,300}" | grep -oE '[0-9a-f]{64}' | head -1
}

# verify_sha256 FILE SHA256
# Removes FILE and fails on a mismatch. An empty SHA256 skips the check.
function verify_sha256() {
    local file="$1" sha="$2"
    if [ -z "${sha}" ]; then
        echo "warning: no checksum available for ${file}, not verified" >&2
        return 0
    fi
    if ! echo "${sha}  ${file}" | sha256sum -c --quiet -; then
        echo "error: checksum mismatch for ${file}, removing it" >&2
        rm -f "${file}"
        return 1
    fi
}

# sdk_latest REPO_XML PREFIX
# Prints the highest numeric, non-preview version of the Android SDK package
# PREFIX, e.g. "platforms;android-" -> 37.2. Codename platforms (UpsideDownCake)
# and beta/rc/canary builds are skipped.
function sdk_latest() {
    sed -n "s/.*path=\"$2\([^\"]*\)\".*/\1/p" <<<"$1" \
        | grep -E '^[0-9]+(\.[0-9]+)*$' | sort -V | tail -1
}

function update_hostname() {
    sudo hostnamectl set-hostname --static ${HOSTNAME}
}

function dnf_conf_update() {
    # Drop-in file: re-runs overwrite it instead of appending to dnf.conf.
    cat <<EOF | sudo tee /etc/dnf/libdnf5.conf.d/20-post-install.conf
[main]
keepcache=False
# fastestmirror=True
# skip_if_unavailable=True
max_parallel_downloads=10
EOF

    sudo dnf -y install fedora-workstation-repositories
    sudo dnf -y install dnf-plugins-core
}

function fedora_upgrade() {
    sudo dnf -y upgrade --downloadonly
    sudo dnf -y upgrade
    # sudo flatpak update --appstream
    # sudo flatpak update
}

function rpmfusion_repo() {
    sudo dnf -y install https://download1.rpmfusion.org/free/fedora/rpmfusion-free-release-$(rpm -E %fedora).noarch.rpm https://download1.rpmfusion.org/nonfree/fedora/rpmfusion-nonfree-release-$(rpm -E %fedora).noarch.rpm
}

function flatpak_repo() {
    sudo dnf -y install flatpak flatpak-builder
    sudo flatpak update --appstream
}

function systool_packages() {
    sudo dnf -y install grubby grub2-efi-x64-modules
    sudo dnf -y install ecryptfs-utils
    sudo dnf -y install gdisk

    # secure boot
    sudo dnf -y install akmods nss-tools  # nss-tools provides modutil

    sudo dnf -y install cronie
    sudo systemctl enable crond.service

    sudo dnf -y install nvme-cli
    sudo dnf -y install ddcutil
    # sudo ddcutil setvcp 10 50

    sudo dnf -y install mc neovim
    sudo dnf -y install sysstat glances

    sudo dnf -y install mesa-vulkan-drivers vulkan-tools

    # sudo dnf -y install inxi
    # sudo inxi --admin --verbosity=7 --filter --no-host

    sudo dnf -y install unrar
}

function devtool_packages() {
    sudo dnf -y install autoconf automake make cmake patch pkgconf libtool
    sudo dnf -y install strace byacc elfutils ltrace valgrind

    sudo dnf -y install binutils bison flex gcc gcc-c++ gdb
    sudo dnf -y install clang clang-tools-extra clang-devel
    sudo dnf -y install llvm llvm-devel

    sudo dnf -y install glibc-devel glibc-static libstdc++-devel kernel-devel
    sudo dnf -y install protobuf protobuf-compiler protobuf-devel
    sudo dnf -y install boost-devel

    sudo dnf -y install git git-lfs
    sudo dnf -y install libsecret libsecret-devel
}

function rpm_devtool_packages() {
    sudo dnf -y install fedora-packager fedora-review
    sudo dnf -y install patchelf
    sudo dnf -y install chrpath
}

function jdk_packages() {
    sudo dnf -y install java-latest-openjdk java-latest-openjdk-devel
}

function container_packages() {
    sudo dnf -y install podman podman-compose podman-remote
    sudo dnf -y install podman-docker docker-compose
    # systemctl --user enable --now podman.socket

    sudo dnf -y install virt-manager
}

function container_user_conf() {
    ## Fix podman-selinux permission issue for custom container storage folder.
    ## ref: https://access.redhat.com/solutions/7021610
    sudo dnf -y install policycoreutils-python-utils   # provides semanage
    GRAPHROOT_PATH=`podman info | grep graphRoot | grep graphRoot: | awk '{print $2}'`
    if [ -n "${GRAPHROOT_PATH}" ]; then
        sudo semanage fcontext -a -e /var/lib/containers ${GRAPHROOT_PATH}
        sudo restorecon -R -v ${GRAPHROOT_PATH}
    fi
}

function kubernetes_packages() {
    sudo dnf -y install kubernetes
    sudo dnf -y install kustomize helm
    sudo dnf -y install opentofu

    # sudo sysctl -w fs.inotify.max_user_instances=1024
    # echo 'fs.inotify.max_user_instances=1024' | sudo tee /etc/sysctl.d/99-kind-inotify.conf
    sudo dnf -y install kind
}

function gcloud_packages() {
    # https://cloud.google.com/sdk/docs/install#rpm
    # Google ships EL builds only; the el10 repo works on Fedora (RHEL 9 style
    # builds are still published as el9). The el10 repo is signed with a
    # different key (rpm-package-key-v10.gpg). The binaries link against
    # libcrypt.so.1, provided by libxcrypt-compat.
    sudo tee /etc/yum.repos.d/google-cloud-sdk.repo <<'EOF'
[google-cloud-cli]
name=Google Cloud CLI
baseurl=https://packages.cloud.google.com/yum/repos/cloud-sdk-el10-x86_64
enabled=1
gpgcheck=1
repo_gpgcheck=0
gpgkey=https://packages.cloud.google.com/yum/doc/rpm-package-key-v10.gpg
EOF
    sudo dnf -y install libxcrypt-compat google-cloud-cli
    # sudo dnf -y install google-cloud-cli-gke-gcloud-auth-plugin
    # gcloud init
}

function firebase_packages() {
    # https://firebase.google.com/docs/cli#install-cli-npm
    # Installs the firebase CLI system-wide under /usr/local.
    npm_packages
    sudo npm install -g firebase-tools
}

function firebase_user_conf() {
    # FlutterFire CLI (flutterfire configure); needs flutter-sdk_package.
    dart pub global activate flutterfire_cli
    # firebase login
}

function graphics_packages() {
    sudo dnf -y install gimp inkscape
    sudo dnf -y install pitivi
}

function graphics_dev_packages() {
    sudo dnf -y install gtk4-devel
    # sudo dnf -y install opencv opencv-devel
    # sudo dnf install xorg-x11-server-Xephyr xorg-x11-server-Xvfb
}

function network_packages() {
    sudo dnf -y install iputils net-tools
    sudo dnf -y install nmap traceroute whois
    sudo dnf -y install wget aria2

    sudo dnf -y install openssh-server
    cat <<EOF | sudo tee /etc/ssh/sshd_config.d/60-login-opts.conf
#ChallengeResponseAuthentication no
#PasswordAuthentication no
#UsePAM no
#PermitRootLogin no
#PermitRootLogin prohibit-password
EOF
    # sudo systemctl restart sshd

    sudo dnf -y install yt-dlp
    # yt-dlp -f 'bestvideo[height<=1080]+bestaudio/best[height<=1080]' YT_PL_LINK
}

function network_extra_packages() {
    # Tailscale VPN
    sudo dnf config-manager -y addrepo --from-repofile=https://pkgs.tailscale.com/stable/fedora/tailscale.repo --overwrite
    sudo dnf -y install tailscale
    # sudo systemctl enable --now tailscaled
    # sudo tailscale up
}

function browser_packages() {
    sudo dnf -y install chromium thunderbird transmission

    sudo dnf -y install firefox
    sudo dnf -y install mozilla-noscript mozilla-ublock-origin

    ## Google Chrome (repo file comes from fedora-workstation-repositories)
    sudo dnf -y install fedora-workstation-repositories
    sudo dnf config-manager setopt google-chrome.enabled=1
    sudo dnf -y install google-chrome-stable

    sudo dnf -y install torbrowser-launcher

    ## Microsoft Edge
    sudo rpm --import https://packages.microsoft.com/keys/microsoft.asc
    sudo dnf config-manager -y addrepo --from-repofile=https://packages.microsoft.com/yumrepos/edge/config.repo
    sudo dnf -y install microsoft-edge-stable

    ## LibreWolf
    # sudo dnf config-manager -y addrepo --from-repofile=https://repo.librewolf.net/librewolf.repo
    # sudo dnf -y install librewolf
}

function go_packages() {
    sudo dnf -y install golang

    sudo rm -rf /opt/go-packages
    sudo mkdir /opt/go-packages

    sudo chown -R root:wheel /opt/go-packages
    sudo chmod -R u+rwX,go+rwX,o-w /opt/go-packages

    cat <<EOF | sudo tee /etc/profile.d/go-packages.sh
export GOPATH=/opt/go-packages
export PATH=\$PATH:\$GOPATH/bin
EOF
    source /etc/profile.d/go-packages.sh
}

function go_extra_packages() {
    (
        source /etc/profile.d/go-packages.sh

        # VSCode go plugin dependencies
        export GO111MODULE=on
        go install -v golang.org/x/tools/gopls@latest
        go install -v github.com/golangci/golangci-lint/cmd/golangci-lint@latest
        go install -v golang.org/x/tools/cmd/goimports@latest
        go install -v github.com/go-delve/delve/cmd/dlv@latest
	go install -v github.com/golangci/golangci-lint/v2/cmd/golangci-lint@latest

        # grpc protobuf
        go install -v github.com/bufbuild/buf/cmd/buf@latest
        go install -v google.golang.org/protobuf/cmd/protoc-gen-go@latest
        go install -v google.golang.org/grpc/cmd/protoc-gen-go-grpc@latest

        # gomobile
        go install -v golang.org/x/mobile/cmd/gobind@latest
        go install -v golang.org/x/mobile/cmd/gomobile@latest
        go install -v github.com/tinygo-org/tinygo@latest

        # google-adk
        go install -v google.golang.org/adk@latest
    )
}

function npm_packages() {
    sudo dnf -y install npm yarn
}

function vscode_package() {
    sudo rpm --import https://packages.microsoft.com/keys/microsoft.asc
    sudo sh -c 'echo -e "[code]\nname=Visual Studio Code\nbaseurl=https://packages.microsoft.com/yumrepos/vscode\nenabled=1\ngpgcheck=1\ngpgkey=https://packages.microsoft.com/keys/microsoft.asc" > /etc/yum.repos.d/vscode.repo'
    sudo dnf -y install code

    echo "fs.inotify.max_user_watches=524288" | sudo tee /etc/sysctl.d/99-inotify-watches.conf
    sudo sysctl --system
}

function vscode_package_user_conf() {
    # code --list-extensions | xargs -L 1 echo code --install-extension
    # code --list-extensions | xargs -L 1 code --uninstall-extension

    ## vscode extensions
    code --install-extension dart-code.dart-code
    code --install-extension dart-code.flutter
    code --install-extension github.github-vscode-theme
    code --install-extension golang.go
    code --install-extension meta.pyrefly
    code --install-extension mhutchie.git-graph
    code --install-extension ms-azuretools.vscode-containers
    code --install-extension ms-python.black-formatter
    code --install-extension ms-python.debugpy
    code --install-extension ms-python.isort
    code --install-extension ms-python.python
    code --install-extension ms-python.vscode-pylance
    code --install-extension ms-python.vscode-python-envs
    code --install-extension ms-toolsai.jupyter
    code --install-extension ms-toolsai.jupyter-keymap
    code --install-extension ms-toolsai.jupyter-renderers
    code --install-extension ms-toolsai.vscode-jupyter-cell-tags
    code --install-extension ms-toolsai.vscode-jupyter-powertoys
    code --install-extension ms-toolsai.vscode-jupyter-slideshow
    code --install-extension ms-vscode-remote.remote-containers
    code --install-extension ms-vsliveshare.vsliveshare
}

function llama_cpp_packages() {
    sudo dnf -y install mesa-vulkan-drivers vulkan-loader vulkan-tools
    sudo dnf -y install llama-cpp
}

function lmstudio_packages() {
    sudo flatpak install -y flathub ai.lmstudio.lm-studio
}

function claudeai_packages() {
    sudo dnf config-manager -y addrepo --from-repofile=https://pkg.claude-desktop-debian.dev/rpm/claude-desktop.repo --overwrite
    sudo dnf -y install claude-desktop

    sudo tee /etc/yum.repos.d/claude-code.repo <<'EOF'
[claude-code]
name=Claude Code
baseurl=https://downloads.claude.ai/claude-code/rpm/stable
enabled=1
gpgcheck=1
gpgkey=https://downloads.claude.ai/keys/claude-code.asc
EOF
    sudo dnf -y install claude-code
}

# json_get KEY JSON
# Prints the string value of KEY from a flat one-key-per-line JSON document.
function json_get() {
    sed -n "s/.*\"$1\"[[:space:]]*:[[:space:]]*\"\([^\"]*\)\".*/\1/p" <<<"$2"
}

function antigravity_packages() {
    local AG_ROOT=/opt/antigravity
    # Pinned fallback versions, used only if the latest can't be read from the
    # official download page below.
    local AG_VERSION="2.29.1-5241471524274176"
    local AG_URL=https://storage.googleapis.com/antigravity-public/antigravity-hub/${AG_VERSION}/linux-x64/Antigravity.tar.gz
    local AG_IDE_VERSION="2.6.0-5526304964083712"
    local AG_IDE_URL=https://edgedl.me.gvt1.com/edgedl/release2/j0qc3/antigravity/stable/${AG_IDE_VERSION}/linux-x64/Antigravity%20IDE.tar.gz

    # Latest hub and IDE tarball URLs, scraped from the official download page.
    local page url
    page=$(curl -fsSL https://antigravity.google/download || true)
    url=$(grep -oE 'https://storage\.googleapis\.com/antigravity-public/antigravity-hub/[^/"]+/linux-x64/Antigravity\.tar\.gz' <<<"${page}" | head -1)
    [ -n "${url}" ] && AG_URL=${url}
    url=$(grep -oE 'https://edgedl\.me\.gvt1\.com/edgedl/release2/[^/]+/antigravity/stable/[^/"]+/linux-x64/Antigravity%20IDE\.tar\.gz' <<<"${page}" | head -1)
    [ -n "${url}" ] && AG_IDE_URL=${url}
    AG_VERSION=$(sed -E 's#.*/antigravity-hub/([^/]+)/.*#\1#' <<<"${AG_URL}")
    AG_IDE_VERSION=$(sed -E 's#.*/stable/([^/]+)/.*#\1#' <<<"${AG_IDE_URL}")
    echo "Antigravity hub ${AG_VERSION}, IDE ${AG_IDE_VERSION}"

    local AG_CLI_BASE
    AG_CLI_BASE=$(curl -fsSL https://antigravity.google/cli/install.sh \
        | sed -n 's|^DOWNLOAD_BASE_URL="\(https://[^"]*\)".*|\1|p')
    AG_CLI_BASE=${AG_CLI_BASE:-https://antigravity-cli-auto-updater-974169037036.us-central1.run.app}

    local AG_FILE="${CACHE}/antigravity-${AG_VERSION}.tar.gz"
    local AG_IDE_FILE="${CACHE}/antigravity-ide-${AG_IDE_VERSION}.tar.gz"
    download "${AG_URL}" "${AG_FILE}" || return 1
    download "${AG_IDE_URL}" "${AG_IDE_FILE}" || return 1

    local manifest AG_CLI_FILE
    manifest=$(curl -fsS "${AG_CLI_BASE}/manifests/linux_amd64.json") \
        || { echo "error: could not fetch antigravity CLI manifest" >&2; return 1; }
    AG_CLI_FILE="${CACHE}/antigravity-cli-$(json_get version "${manifest}").tar.gz"
    download "$(json_get url "${manifest}")" "${AG_CLI_FILE}" || return 1
    if ! echo "$(json_get sha512 "${manifest}")  ${AG_CLI_FILE}" | sha512sum -c --quiet -; then
        echo "error: antigravity CLI checksum mismatch, removing ${AG_CLI_FILE}" >&2
        rm -f "${AG_CLI_FILE}"
        return 1
    fi

    sudo rm -rf ${AG_ROOT}
    sudo mkdir -p ${AG_ROOT}/{bin,resources,antigravity,antigravity-ide,antigravity-cli}

    sudo tar -zxf "${AG_FILE}" -C ${AG_ROOT}/antigravity/ --strip-components=1
    npm_packages   # npx is needed to extract the icon below
    (
        cd ${AG_ROOT}/antigravity/resources/ || exit 1
        sudo npx --yes @electron/asar@latest extract-file ${AG_ROOT}/antigravity/resources/app.asar icon.png
    )

    sudo tar -zxf "${AG_IDE_FILE}" -C ${AG_ROOT}/antigravity-ide/ --strip-components=1
    sudo tar -zxf "${AG_CLI_FILE}" -C ${AG_ROOT}/antigravity-cli/ || return 1
    sudo mv ${AG_ROOT}/antigravity-cli/antigravity ${AG_ROOT}/antigravity-cli/antigravity-cli

    sudo ln -sf ${AG_ROOT}/antigravity/antigravity-app ${AG_ROOT}/bin/antigravity-app
    sudo ln -sf ${AG_ROOT}/antigravity-ide/bin/antigravity-ide ${AG_ROOT}/bin/antigravity-ide
    sudo ln -sf ${AG_ROOT}/antigravity-cli/antigravity-cli ${AG_ROOT}/bin/antigravity-cli
    sudo ln -sf ${AG_ROOT}/bin/antigravity-cli ${AG_ROOT}/bin/agy

    # antigravity-app.desktop (Basic Launcher)
    cat <<EOF | sudo tee "${AG_ROOT}/resources/antigravity-app.desktop" > /dev/null
[Desktop Entry]
Type=Application
Name=Antigravity
Icon=${AG_ROOT}/antigravity/resources/icon.png
Exec=${AG_ROOT}/bin/antigravity-app %F
Terminal=false
StartupNotify=true
StartupWMClass=antigravity
Categories=Development;IDE;
MimeType=application/x-code-workspace;inode/directory;text/plain;
EOF
    sudo ln -sf "${AG_ROOT}/resources/antigravity-app.desktop" /usr/share/applications/antigravity-app.desktop

    # antigravity-url-handler.desktop (Hidden Basic URL Handler)
    cat <<EOF | sudo tee "${AG_ROOT}/resources/antigravity-url-handler.desktop" > /dev/null
[Desktop Entry]
Name=Antigravity - URL Handler
Comment=Handle Antigravity custom URL protocols
GenericName=Text Editor
Exec=${AG_ROOT}/bin/antigravity-app --open-url %U
Icon=${AG_ROOT}/antigravity/resources/icon.png
Type=Application
NoDisplay=true
StartupNotify=true
StartupWMClass=antigravity
Categories=Development;IDE;
MimeType=x-scheme-handler/antigravity;
EOF
    sudo ln -sf "${AG_ROOT}/resources/antigravity-url-handler.desktop" /usr/share/applications/antigravity-url-handler.desktop

    # antigravity-ide.desktop (Full Featured IDE Launcher with Window Management)
    cat <<EOF | sudo tee "${AG_ROOT}/resources/antigravity-ide.desktop" > /dev/null
[Desktop Entry]
Name=Antigravity IDE
CommonName=Text Editor
Comment=Code Editing. Redefined.
GenericName=Text Editor
Exec=${AG_ROOT}/bin/antigravity-ide %F
Icon=${AG_ROOT}/antigravity-ide/resources/app/resources/linux/code.png
Type=Application
StartupNotify=true
StartupWMClass=antigravity
Terminal=false
Categories=Development;IDE;TextEditor;
MimeType=application/x-code-workspace;inode/directory;text/plain;text/x-chdr;text/x-csrc;text/x-c++;text/x-c++src;text/x-java;text/x-python;application/x-php;text/html;text/css;application/javascript;application/json;
Actions=new-empty-window;

[Desktop Action new-empty-window]
Name=New Empty Window
Exec=${AG_ROOT}/bin/antigravity-ide --new-window %F
Icon=${AG_ROOT}/antigravity-ide/resources/app/resources/linux/code.png
EOF
    sudo ln -sf "${AG_ROOT}/resources/antigravity-ide.desktop" /usr/share/applications/antigravity-ide.desktop

    # antigravity-ide-url-handler.desktop (Hidden Full IDE URL Handler)
    cat <<EOF | sudo tee "${AG_ROOT}/resources/antigravity-ide-url-handler.desktop" > /dev/null
[Desktop Entry]
Name=Antigravity IDE - URL Handler
Comment=Handle Antigravity custom URL protocols
GenericName=Text Editor
Exec=${AG_ROOT}/bin/antigravity-ide --open-url %U
Icon=${AG_ROOT}/antigravity-ide/resources/app/resources/linux/code.png
Type=Application
NoDisplay=true
StartupNotify=true
StartupWMClass=antigravity
Categories=Development;IDE;
MimeType=x-scheme-handler/antigravity-ide;
EOF
    sudo ln -sf "${AG_ROOT}/resources/antigravity-ide-url-handler.desktop" /usr/share/applications/antigravity-ide-url-handler.desktop

    # Update the system-wide desktop database
    sudo update-desktop-database /usr/share/applications/
    xdg-mime query default x-scheme-handler/antigravity
    xdg-mime query default x-scheme-handler/antigravity-ide
    # # testing
    # xdg-open "antigravity://oauth-success"
    # xdg-open "antigravity-ide://oauth-success"

    cat <<EOF | sudo tee /etc/profile.d/antigravity.sh > /dev/null
export ANTIGRAVITY_ROOT=${AG_ROOT}
export PATH=\$PATH:\$ANTIGRAVITY_ROOT/bin
EOF
    # source /etc/profile.d/antigravity.sh

    sudo chown -R root:root "${AG_ROOT}"
    sudo chmod -R u+rwX,go+rX,go-w "${AG_ROOT}"

    # Restrict Antigravity memory usage.
    # cat <<EOF | sudo tee /etc/systemd/system/antigravity-total.slice
# [Unit]
# Description=Hard Memory Cap for ALL Antigravity Instances
# [Slice]
# MemoryMax=16G
# EOF
#     sudo systemctl daemon-reload
}

function antigravity_ide_package_user_conf() {
    # antigravity-ide --list-extensions | xargs -L 1 echo antigravity-ide --install-extension
    # antigravity-ide --list-extensions | xargs -L 1 antigravity-ide --uninstall-extension

    ## antigravity extensions
    antigravity-ide --install-extension dart-code.dart-code
    antigravity-ide --install-extension dart-code.flutter
    antigravity-ide --install-extension github.github-vscode-theme
    antigravity-ide --install-extension golang.go
    antigravity-ide --install-extension google.colab
    antigravity-ide --install-extension meta.pyrefly
    antigravity-ide --install-extension ms-python.debugpy
    antigravity-ide --install-extension ms-python.isort
    antigravity-ide --install-extension ms-python.python
    antigravity-ide --install-extension ms-python.vscode-python-envs
    antigravity-ide --install-extension ms-toolsai.jupyter
    antigravity-ide --install-extension ms-toolsai.jupyter-keymap
    antigravity-ide --install-extension ms-toolsai.jupyter-renderers
    antigravity-ide --install-extension ms-toolsai.vscode-jupyter-cell-tags
    antigravity-ide --install-extension ms-toolsai.vscode-jupyter-slideshow
}

function git_user_conf() {
    # git config --global core.editor "code --wait"
    git config --global core.editor "nvim"

    # git config --global user.name "USER_NAME"
    # git config --global user.email "USER_EMAIL"
}

function android-sdk_packages(){
    # https://developer.android.com/studio#command-line-tools-only
    # Pinned fallbacks, used only if the latest can't be read online below.
    ANDROID_COMMANDLINE_TOOLS_VERSION=15859902_latest
    ANDROID_SDK_API_RELEASE=37.0
    ANDROID_SDK_BUILD_TOOLS_VERSION=37.0.0
    ANDROID_NDK_VERSION=30.0.14904198

    local page repo sysimg_xml v ANDROID_COMMANDLINE_TOOLS_SHA256=""

    # Latest command-line tools and their SHA-256, from the Android Studio download page.
    page=$(curl -fsSL https://developer.android.com/studio || true)
    v=$(grep -oE 'commandlinetools-linux-[0-9]+_latest\.zip' <<<"${page}" | head -1)
    if [ -n "${v}" ]; then
        ANDROID_COMMANDLINE_TOOLS_VERSION=${v#commandlinetools-linux-}
        ANDROID_COMMANDLINE_TOOLS_VERSION=${ANDROID_COMMANDLINE_TOOLS_VERSION%.zip}
        ANDROID_COMMANDLINE_TOOLS_SHA256=$(page_sha256 "${page}" "${v}")
    fi

    # Latest platform, build-tools and NDK, from Google's SDK repository. These
    # versions are independent (build-tools don't follow the API level).
    repo=$(curl -fsSL https://dl.google.com/android/repository/repository2-3.xml || true)
    v=$(sdk_latest "${repo}" 'platforms;android-');  [ -n "${v}" ] && ANDROID_SDK_API_RELEASE=${v}
    v=$(sdk_latest "${repo}" 'build-tools;');        [ -n "${v}" ] && ANDROID_SDK_BUILD_TOOLS_VERSION=${v}
    v=$(sdk_latest "${repo}" 'ndk;');                [ -n "${v}" ] && ANDROID_NDK_VERSION=${v}

    ANDROID_COMMANDLINE_TOOLS_PKG_FILE=commandlinetools-linux-${ANDROID_COMMANDLINE_TOOLS_VERSION}.zip
    ANDROID_COMMANDLINE_TOOLS_URL=https://dl.google.com/android/repository/${ANDROID_COMMANDLINE_TOOLS_PKG_FILE}
    ANDROID_SDK_PLATFORM_VERSION=${ANDROID_SDK_API_RELEASE}
    echo "Android: cmdline-tools ${ANDROID_COMMANDLINE_TOOLS_VERSION}, platform ${ANDROID_SDK_PLATFORM_VERSION}, build-tools ${ANDROID_SDK_BUILD_TOOLS_VERSION}, NDK ${ANDROID_NDK_VERSION}"

    ANDROID_HOME=/opt/android-sdk

    download "${ANDROID_COMMANDLINE_TOOLS_URL}" "${CACHE}/android-${ANDROID_COMMANDLINE_TOOLS_PKG_FILE}" || return 1
    verify_sha256 "${CACHE}/android-${ANDROID_COMMANDLINE_TOOLS_PKG_FILE}" "${ANDROID_COMMANDLINE_TOOLS_SHA256}" || return 1

    sudo rm -rf ${ANDROID_HOME}
    sudo  mkdir -p ${ANDROID_HOME}

    sudo unzip ${CACHE}/android-${ANDROID_COMMANDLINE_TOOLS_PKG_FILE} -d ${ANDROID_HOME}/
    sudo chown -R root:wheel ${ANDROID_HOME}
    sudo chmod -R u+rwX,go+rwX,o-w ${ANDROID_HOME}

    cat <<EOF | sudo tee /etc/profile.d/android-sdk.sh
export ANDROID_HOME=/opt/android-sdk
export ANDROID_SDK_ROOT=\$ANDROID_HOME
export ANDROID_NDK_ROOT=\$ANDROID_HOME/ndk/${ANDROID_NDK_VERSION}
export ANDROID_NDK_HOME=\$ANDROID_NDK_ROOT
export PATH=\$PATH:\$ANDROID_HOME/cmdline-tools/latest/bin:\$ANDROID_HOME/platform-tools:\$ANDROID_HOME/emulator
EOF

    source /etc/profile.d/android-sdk.sh

    # Install baseline packages
    # ${ANDROID_HOME}/cmdline-tools/bin/sdkmanager --sdk_root=${ANDROID_HOME}/ --list
    yes | ${ANDROID_HOME}/cmdline-tools/bin/sdkmanager --sdk_root=${ANDROID_HOME}/ --licenses
    ${ANDROID_HOME}/cmdline-tools/bin/sdkmanager --sdk_root=${ANDROID_HOME}/  "cmdline-tools;latest"
    yes | ${ANDROID_HOME}/cmdline-tools/bin/sdkmanager --sdk_root=${ANDROID_HOME}/ --licenses
    ${ANDROID_HOME}/cmdline-tools/bin/sdkmanager --sdk_root=${ANDROID_HOME}/ "platform-tools"
    yes | ${ANDROID_HOME}/cmdline-tools/bin/sdkmanager --sdk_root=${ANDROID_HOME}/ --licenses
    ${ANDROID_HOME}/cmdline-tools/bin/sdkmanager --sdk_root=${ANDROID_HOME}/ "build-tools;${ANDROID_SDK_BUILD_TOOLS_VERSION}"
    yes | ${ANDROID_HOME}/cmdline-tools/bin/sdkmanager --sdk_root=${ANDROID_HOME}/ --licenses
    ${ANDROID_HOME}/cmdline-tools/bin/sdkmanager --sdk_root=${ANDROID_HOME}/ "platforms;android-${ANDROID_SDK_PLATFORM_VERSION}"
    yes | ${ANDROID_HOME}/cmdline-tools/bin/sdkmanager --sdk_root=${ANDROID_HOME}/ --licenses
    ${ANDROID_HOME}/cmdline-tools/bin/sdkmanager --sdk_root=${ANDROID_HOME}/ "ndk;${ANDROID_NDK_VERSION}"
    yes | ${ANDROID_HOME}/cmdline-tools/bin/sdkmanager --sdk_root=${ANDROID_HOME}/ --licenses
    ${ANDROID_HOME}/cmdline-tools/bin/sdkmanager --sdk_root=${ANDROID_HOME}/ "emulator"
    yes | ${ANDROID_HOME}/cmdline-tools/bin/sdkmanager --sdk_root=${ANDROID_HOME}/ --licenses
    # Emulator image: skip with a warning if none exists yet for this API level
    # (images are published separately from platforms).
    local sysimg="system-images;android-${ANDROID_SDK_PLATFORM_VERSION};google_apis_playstore_ps16k;x86_64"
    sysimg_xml=$(curl -fsSL https://dl.google.com/android/repository/sys-img/google_apis_playstore/sys-img2-4.xml || true)
    if [ -z "${sysimg_xml}" ] || grep -qF "path=\"${sysimg}\"" <<<"${sysimg_xml}"; then
        ${ANDROID_HOME}/cmdline-tools/bin/sdkmanager --sdk_root=${ANDROID_HOME}/ "${sysimg}"
        yes | ${ANDROID_HOME}/cmdline-tools/bin/sdkmanager --sdk_root=${ANDROID_HOME}/ --licenses
    else
        echo "warning: no ${sysimg} available, skipping emulator image" >&2
    fi

    sudo chown -R root:wheel ${ANDROID_HOME}
    sudo chmod -R u+rwX,go+rwX,o-w ${ANDROID_HOME}

    # sudo dnf -y copr enable zeno/scrcpy
    # rpmfusion_repo
    # sudo dnf -y --allowerasing install ffmpeg-free
    # sudo dnf -y install scrcpy
}

function android-studio_package(){
    # Pinned fallback, used only if the latest can't be read from the download page.
    ANDROID_STUDIO_RELEASE=2026.2.2.9
    ANDROID_STUDIO_RELEASE_NAME=rabbit2-patch1

    # Latest Android Studio link and its SHA-256, from the download page.
    local page url ANDROID_STUDIO_SHA256=""
    page=$(curl -fsSL https://developer.android.com/studio || true)
    url=$(grep -oE 'https://[^"<> ]*/ide-zips/[^/"<> ]+/android-studio-[^/"<> ]*-linux\.tar\.gz' <<<"${page}" | head -1)
    if [ -n "${url}" ]; then
        ANDROID_STUDIO_RELEASE=$(sed -E 's#.*/ide-zips/([^/]+)/.*#\1#' <<<"${url}")
        ANDROID_STUDIO_RELEASE_NAME=$(sed -E 's#.*/android-studio-(.*)-linux\.tar\.gz#\1#' <<<"${url}")
        ANDROID_STUDIO_SHA256=$(page_sha256 "${page}" "android-studio-${ANDROID_STUDIO_RELEASE_NAME}-linux.tar.gz")
    fi
    echo "Android Studio ${ANDROID_STUDIO_RELEASE} (${ANDROID_STUDIO_RELEASE_NAME})"

    local studio_file="${CACHE}/android-studio-${ANDROID_STUDIO_RELEASE_NAME}-linux.tar.gz"
    download https://edgedl.me.gvt1.com/android/studio/ide-zips/${ANDROID_STUDIO_RELEASE}/android-studio-${ANDROID_STUDIO_RELEASE_NAME}-linux.tar.gz "${studio_file}" || return 1
    verify_sha256 "${studio_file}" "${ANDROID_STUDIO_SHA256}" || return 1

    sudo rm -rf /opt/android-studio
    sudo  mkdir -p /opt/android-studio

    sudo tar zxfv "${studio_file}" -C /opt/
    sudo chown -R root:wheel /opt/android-studio
    sudo chmod -R u+rwX,go+rwX,o-w /opt/android-studio

    cat <<EOF | sudo tee /opt/android-studio/android-studio.desktop
[Desktop Entry]
Type=Application
Name=Android Studio
Icon=/opt/android-studio/bin/studio.png
Exec=env _JAVA_OPTIONS=-Djava.io.tmpdir=/var/tmp /opt/android-studio/bin/studio
Terminal=false
Categories=Development;IDE;
EOF

    sudo cp /opt/android-studio/android-studio.desktop /usr/share/applications/android-studio.desktop
    source /etc/profile.d/android-sdk.sh
}

function flutter-sdk_package() {
    #sudo dnf -y install libstdc++.i686

    # https://docs.flutter.dev/install/archive
    # Pinned fallback, used only if the latest can't be read from the release feed.
    FLUTTER_VERSION="3.50.0-stable"

    # Latest stable release and its SHA-256, from Flutter's release feed.
    local feed v FLUTTER_SHA256=""
    feed=$(curl -fsSL https://storage.googleapis.com/flutter_infra_release/releases/releases_linux.json || true)
    v=$(python3 -I -c '
import json, sys
d = json.load(sys.stdin)
h = d["current_release"]["stable"]
r = next(r for r in d["releases"] if r["hash"] == h and r["channel"] == "stable")
print(r["archive"], r["sha256"])
' <<<"${feed}" 2>/dev/null)
    if [ -n "${v}" ]; then
        FLUTTER_SHA256=${v#* }
        FLUTTER_VERSION=$(basename "${v% *}" .tar.xz)
        FLUTTER_VERSION=${FLUTTER_VERSION#flutter_linux_}
    fi
    echo "Flutter ${FLUTTER_VERSION}"

    download https://storage.googleapis.com/flutter_infra_release/releases/stable/linux/flutter_linux_${FLUTTER_VERSION}.tar.xz "${CACHE}/flutter_linux_${FLUTTER_VERSION}.tar.xz" || return 1
    verify_sha256 "${CACHE}/flutter_linux_${FLUTTER_VERSION}.tar.xz" "${FLUTTER_SHA256}" || return 1
    sudo rm -rf /opt/flutter-sdk
    sudo mkdir -p /opt/flutter-sdk

    sudo tar -xf ${CACHE}/flutter_linux_${FLUTTER_VERSION}.tar.xz -C /opt/flutter-sdk/
    # sudo git clone -b main https://github.com/flutter/flutter.git /opt/flutter-sdk/ --depth=1

    sudo mkdir /opt/flutter-sdk/flutter/pub_cache
    sudo chown -R root:wheel /opt/flutter-sdk
    sudo chmod -R u+rwX,go+rwX,o-w /opt/flutter-sdk

    cat <<EOF | sudo tee /etc/profile.d/flutter-sdk.sh
export FLUTTER_ROOT=/opt/flutter-sdk/flutter
export PUB_CACHE=\$FLUTTER_ROOT/pub_cache
export ENABLE_FLUTTER_DESKTOP=true
export PATH=\$PATH:\$FLUTTER_ROOT/bin:\$PUB_CACHE/bin
EOF
    source /etc/profile.d/flutter-sdk.sh

    sudo dnf -y install egl-utils
    ## Linux app development dependencies.
    sudo dnf -y install ninja-build
    sudo dnf -y install gtk3-devel
}

function flutter-sdk_user_conf() {
    git config --global --add safe.directory /opt/flutter-sdk/flutter

    flutter upgrade --force

    flutter doctor
    flutter doctor --android-licenses
    flutter precache
    flutter config --enable-linux-desktop
    flutter config --enable-windows-desktop
    flutter config --enable-macos-desktop
    flutter config --no-enable-web
    flutter --disable-analytics

    dart --disable-analytics
    dart pub global activate protoc_plugin
    flutter pub global deactivate devtools
}

function python_packages() {
    sudo dnf -y install python3-virtualenv python3-poetry
    sudo dnf -y install python3-pylint python3-autopep8
    sudo dnf -y install python3-numpy python3-scipy python3-pandas
    sudo dnf -y install python3-matplotlib
    # sudo dnf -y install python3-opencv
    sudo dnf -y install python3-sqlalchemy python3-pydantic
    sudo dnf -y install python3-scikit-learn
    sudo dnf -y install python3-ipykernel python3-ipywidgets python3-notebook
    sudo dnf -y install python3-torch python3-torchdata python3-torchvision python3-torchaudio python3-torchtext

    sudo dnf -y install python3-devel
    sudo dnf -y install uv
}

function python_virtualenv_packages() {
    PYTHON_VERSION=3.15
    VENV=pyvenv_315
    VENV_FOLDER=/opt/python_venv/${VENV}

    ## virtualenvs
    sudo rm -rf ${VENV_FOLDER}
    sudo mkdir -p ${VENV_FOLDER}
    sudo chown -R root:wheel ${VENV_FOLDER}
    sudo chmod -R u+rwX,go+rwX,o-w ${VENV_FOLDER}

    /usr/bin/python${PYTHON_VERSION} -m venv --system-site-packages --symlinks ${VENV_FOLDER}

    if source ${VENV_FOLDER}/bin/activate; then
        pip install --upgrade pip && \
        pip install black && \
        pip install litellm && \
        pip install google-genai google-adk && \
        pip install google-antigravity \
            || echo "error: pip install into ${VENV_FOLDER} failed" >&2
        deactivate
    else
        echo "error: could not activate ${VENV_FOLDER}" >&2
    fi

    sudo dnf -y install python3.12
    PYTHON_VERSION=3.12
    VENV=pyvenv_312
    VENV_FOLDER=/opt/python_venv/${VENV}

    ## virtualenvs
    sudo rm -rf ${VENV_FOLDER}
    sudo mkdir -p ${VENV_FOLDER}
    sudo chown -R root:wheel ${VENV_FOLDER}
    sudo chmod -R u+rwX,go+rwX,o-w ${VENV_FOLDER}

    /usr/bin/python${PYTHON_VERSION} -m venv ${VENV_FOLDER}

    if source ${VENV_FOLDER}/bin/activate; then
        pip install --upgrade pip && \
        pip install black ipykernel && \
        pip install numpy pandas matplotlib scikit-learn && \
        pip install torch torchvision --index-url https://download.pytorch.org/whl/cpu && \
        pip install litellm 'litellm[proxy]' && \
        pip install google-genai google-adk && \
        pip install google-antigravity \
            || echo "error: pip install into ${VENV_FOLDER} failed" >&2
        deactivate
    else
        echo "error: could not activate ${VENV_FOLDER}" >&2
    fi
}

function python_user_conf() {
    VENV=pyvenv_314
    VENV_FOLDER=/opt/python_venv/${VENV}
    mkdir -p ~/.virtualenvs
    ln -sfn ${VENV_FOLDER} ~/.virtualenvs/${VENV}

    VENV=pyvenv_312
    VENV_FOLDER=/opt/python_venv/${VENV}
    mkdir -p ~/.virtualenvs
    ln -sfn ${VENV_FOLDER} ~/.virtualenvs/${VENV}

    rm -rf ~/.venv
    ln -sfn ~/.virtualenvs/${VENV} ~/.venv
}

function rust_packages() {
    sudo dnf -y install rust cargo
}

function gnome_packages() {
    sudo dnf -y install gnome-tweaks
    sudo dnf -y install gnome-boxes
    sudo dnf -y install gnome-sound-recorder
    sudo dnf -y install gnome-firmware
    sudo dnf -y install foliate papers
    sudo dnf -y install calibre python3-tzlocal

    sudo dnf -y install gnome-extensions-app
    sudo dnf -y install gnome-shell-extension-dash-to-dock
    sudo dnf -y install gnome-shell-extension-screenshot-window-sizer
    sudo dnf -y install gnome-shell-extension-dash-to-panel.noarch

    sudo dnf -y install gtk-v4l

    sudo dnf -y install --allowerasing obs-studio
    sudo dnf -y install --allowerasing x264 obs-studio-plugin-x264

    sudo dnf -y install NetworkManager-ssh-gnome NetworkManager-openconnect-gnome
    sudo dnf -y install NetworkManager-pptp-gnome NetworkManager-vpnc-gnome NetworkManager-openvpn-gnome

    # sudo dnf -y install calibre
    # gsettings set org.gnome.desktop.interface text-scaling-factor 1.25
}

function tex_pandoc_packages() {
    sudo dnf -y install pandoc pandoc-pdf
    sudo dnf -y install texlive texlive-svg texlive-trimspaces
    sudo dnf -y install texlive-preprint texlive-algorithmicx texlive-mdwtools texlive-latexindent
    sudo dnf -y install texlive-nature texlive-threeparttable texlive-sttools texlive-appendix texlive-wrapfig texlive-multirow texlive-ncctools texlive-framed texlive-anyfontsize texlive-draftwatermark texlive-breakurl
    sudo dnf -y install texlive-moreverb texlive-comment texlive-enumitem
    sudo dnf -y install latexmk

    # Convert epub to html
    # pandoc FILENAME.epub --webtex -f epub -t html --embed-resources --standalone -o FILENAME.html
    # Remove all href from generated html
    # sed -i 's|<a[^>]\+>|<a>|g' FILENAME.html
}

function markdown_packages() {
    sudo flatpak install -y flathub md.obsidian.Obsidian
}

function font_packages() {
    sudo dnf -y install liberation-fonts-all
    sudo dnf -y install google-roboto-fonts
    sudo dnf -y install google-roboto-mono-fonts
    sudo dnf -y install google-roboto-slab-fonts
    sudo dnf -y install google-roboto-condensed-fonts
    sudo dnf -y install google-arimo-fonts
    sudo dnf -y install google-cousine-fonts
    sudo dnf -y install google-carlito-fonts
    sudo dnf -y install google-go-fonts
    sudo dnf -y install google-go-mono-fonts
    sudo dnf -y install google-go-smallcaps-fonts
    sudo dnf -y install google-tinos-fonts
    sudo dnf -y install fira-code-fonts
    sudo dnf -y install jetbrains-mono-fonts-all
    sudo dnf -y install ht-alegreya-fonts
    sudo dnf -y install ht-alegreya-sans-fonts
    sudo dnf -y install vernnobile-nunito-fonts
    sudo dnf -y install vernnobile-oswald-fonts
    sudo dnf -y install vernnobile-muli-fonts
    sudo dnf -y install typetogether-literata-fonts
    sudo dnf -y install fira-code-fonts
    sudo dnf -y install sorkintype-merriweather-fonts sorkintype-merriweather-sans-fonts
}

function libreoffice_packages() {
    sudo dnf -y install libreoffice-writer
    sudo dnf -y install libreoffice-calc
    sudo dnf -y install libreoffice-impress
    sudo dnf -y install libreoffice-draw
    sudo dnf -y install libreoffice-math
}

function codec_packages() {
    sudo dnf config-manager setopt fedora-cisco-openh264.enabled=1
    sudo dnf -y install openh264
    sudo dnf -y install gstreamer1-plugin-openh264 mozilla-openh264 gstreamer1-libav
}

function database_packages() {
   sudo dnf -y install postgresql postgresql-server
   sudo dnf -y install mariadb mariadb-server
   sudo dnf -y install sqlite sqlite-devel
}

function httpd_service() {
    sudo dnf -y install httpd policycoreutils-python-utils   # second package provides semanage

    sudo mkdir -p /home/public
    sudo chown root:wheel /home/public
    sudo chmod 2775 /home/public   # setgid: new files keep the wheel group

    # Persistent SELinux label (survives relabels, unlike chcon).
    # -a adds the rule; on re-runs it already exists, so fall back to -m (modify).
    sudo semanage fcontext -a -t httpd_sys_content_t '/home/public(/.*)?' 2>/dev/null \
        || sudo semanage fcontext -m -t httpd_sys_content_t '/home/public(/.*)?'
    sudo restorecon -R -v /home/public

    # Serve it at http://<host>/public/ — no symlink into /var/www/html needed.
    sudo rm -f /var/www/html/public   # remove the old symlink from earlier runs, if any
    cat <<'EOF' | sudo tee /etc/httpd/conf.d/public.conf
Alias /public /home/public
<Directory /home/public>
    Options Indexes
    Require all granted
</Directory>
EOF
    sudo httpd -t   # config syntax check

    # Installed but not started at boot; start on demand.
    sudo systemctl disable httpd
    # sudo systemctl start httpd
}

function laptop_mode() {
    sudo dnf -y install tuned tuned-ppd
    sudo systemctl enable tuned.service --now

    sudo dnf -y install powertop
    sudo systemctl disable powertop.service --now

    ##
    # sudo systemctl edit powertop.service
    ## Add following to drop-in section
    # [Service]
    # ExecStartPost=/bin/bash -c 'echo on > /sys/bus/usb/devices/3-2/power/control'
    ##

    sudo systemctl daemon-reload
}

function thinkpad_packages() {
    # battery-threshold.service
    cat <<EOF | sudo tee /etc/systemd/system/battery-threshold.service
[Unit]
Description=Set ThinkPad Battery Charge Thresholds
After=multi-user.target

[Service]
Type=oneshot
ExecStart=/bin/sh -c 'echo 70 > /sys/class/power_supply/BAT0/charge_control_start_threshold && echo 75 > /sys/class/power_supply/BAT0/charge_control_end_threshold'
RemainAfterExit=yes

[Install]
WantedBy=multi-user.target
EOF
    sudo systemctl enable --now battery-threshold.service

    # sudo dnf remove -y tuned tuned-ppd
    # sudo dnf install -y tlp tlp-ppd tlp-rdw
    # sudo systemctl disable tuned.service --now
    # sudo systemctl enable tlp.service --now

    # Auto decrypt luks using TPM2
    sudo dnf -y install systemd-udev dracut
    # sudo systemd-cryptenroll --wipe-slot tpm2 --tpm2-device auto --tpm2-pcrs "1+3+5+7+11+12+14+15" /dev/nvme1n1p3
    # sudo dracut -f
}

function security_packages() {
    sudo dnf -y install firewalld

    sudo dnf -y install aide
    #sudo aide --init
    #sudo aide --update
    #sudo mv /var/lib/aide/aide.db.new.gz /var/lib/aide/aide.db.gz
    #sudo aide --check

    ## /etc/crontab
    ## 05 4 * * * root /usr/sbin/aide --check
}

function firewall_services() {
    sudo systemctl enable firewalld
    sudo systemctl restart firewalld
}

function firewall_user_services() {
    sudo firewall-cmd --set-default-zone=public
    sudo firewall-cmd --get-active-zones

    sudo firewall-cmd --add-service=http --zone=public
    sudo firewall-cmd --add-service=https --zone=public
    sudo firewall-cmd --add-port=8080/tcp --zone=public
    sudo firewall-cmd --add-interface=tailscale0 --zone=public
    # sudo firewall-cmd --zone=public --add-port=3389/tcp --timeout=5m
    sudo firewall-cmd --add-port=5555/tcp --zone=public

    sudo firewall-cmd --list-all --zone=public

    sudo firewall-cmd --runtime-to-permanent
    sudo firewall-cmd --reload
    sudo systemctl enable firewalld
}

function misc_services() {
    # disabled (un-necessary for personal workstation?)
    sudo systemctl disable --now sysstat
}

function intel_packages() {
    sudo dnf -y install intel-level-zero intel-level-zero-devel
    sudo dnf -y install openvino
    sudo dnf -y install intel-npu-driver
    sudo usermod -a -G render $USER

    sudo dnf -y install python3-openvino
}

function amd_packages() {
    sudo dnf -y install hipcc hipcc-amd rocm-dev rocm-runtime-devel
    sudo dnf -y install rocblas-devel rocrand-devel rocfft-devel rocsparse-devel
    sudo dnf -y install rocm-hip-devel miopen-hip-devel rccl-devel
    sudo dnf -y install rocprim-devel hipcub-devel rocthrust-devel
    sudo dnf -y install rocm-cmake rocminfo
}

function install_all_modules() {
    echo "install_all_modules"

    # update_hostname
    # dnf_conf_update
      fedora_upgrade
    # rpmfusion_repo
    # flatpak_repo

    # systool_packages
    # devtool_packages
    # rpm_devtool_packages
    # jdk_packages
    # container_packages
    # kubernetes_packages
    # graphics_packages
    # graphics_dev_packages
    # network_packages
    # browser_packages
    # python_packages
    # rust_packages
    # gnome_packages
    # vscode_package
    # go_packages
    # npm_packages
    # font_packages
    # codec_packages
    # libreoffice_packages
    # database_packages
    # security_packages
    # tex_pandoc_packages
    # markdown_packages
    # laptop_mode
    # thinkpad_packages

    # httpd_service
    # firewall_services
    # firewall_user_services
    # misc_services

    # intel_packages
    # amd_packages

    # network_extra_packages
    # lmstudio_packages
    # llama_cpp_packages
    # claudeai_packages
    # antigravity_packages

    # android-sdk_packages
    # android-studio_package
    # flutter-sdk_package
    # go_extra_packages
    # python_virtualenv_packages
    # gcloud_packages
    # firebase_packages
}

function install_all_user_modules() {
    echo "install_all_user_modules"

    # Pick up PATH/env for SDKs installed earlier in this run. install_all_modules
    # ran in its own pipeline subshell, so its `source` calls didn't carry over.
    local f
    for f in /etc/profile.d/{go-packages,android-sdk,flutter-sdk,antigravity}.sh; do
        [ -r "${f}" ] && source "${f}"
    done

    # git_user_conf
    # vscode_package_user_conf
    # antigravity_ide_package_user_conf
    # flutter-sdk_user_conf
    # firebase_user_conf
    # python_user_conf
    # container_user_conf
}

install_all_modules 2>&1 | tee fedora_install.log
install_all_user_modules 2>&1 | tee -a fedora_install.log

# Show any problems and exit non-zero if there were some; exit 0 on a clean run.
if grep -inE 'error|failed|no match' fedora_install.log; then
    exit 1
fi
