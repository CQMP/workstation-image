# syntax=docker/dockerfile:1
# Pin to a specific digest so BuildKit layer cache survives across builds.
# Update this digest periodically (monthly) to pick up base OS security patches:
#   curl -fsSL "https://quay.io/api/v1/repository/centos-bootc/centos-bootc/tag/?specificTag=stream9&onlyActiveTags=true" \
#     | python3 -c "import sys,json; print(json.load(sys.stdin)['tags'][0]['manifest_digest'])"
FROM quay.io/centos-bootc/centos-bootc:stream9@sha256:da2445db6719c694c5cca67f8679374b16156199470d65fde178bbb794b2c361

RUN dnf install -y \
    # Desktop
    gnome-shell \
    gdm \
    gnome-terminal \
    gnome-session \
    # Dev tools
    gcc \
    gcc-c++ \
    gcc-gfortran \
    make \
    cmake \
    git \
    python3 \
    python3-pip \
    python3-devel \
    # Node.js (prerequisite for per-user Claude Code: npm install -g @anthropic-ai/claude-code)
    nodejs \
    npm \
    # GRUB EFI tools (for rebuilding USB installer EFI binaries)
    grub2-efi-x64-modules \
    grub2-tools-extra \
    # SSH
    openssh-server \
    # LDAP/auth
    sssd \
    sssd-ldap \
    sssd-tools \
    oddjob \
    oddjob-mkhomedir \
    authselect \
    # NFS/autofs for home directories
    autofs \
    nfs-utils \
    && dnf clean all

RUN systemctl enable gdm \
    && systemctl enable sshd \
    && systemctl enable sssd \
    && systemctl enable oddjobd \
    && systemctl enable autofs \
    && systemctl enable nfs-server

RUN authselect select sssd with-mkhomedir --force

# EPEL + CRB (CodeReady Builder) — CRB provides eigen3-devel and HTCondor deps
RUN dnf install -y \
    https://dl.fedoraproject.org/pub/epel/epel-release-latest-9.noarch.rpm \
    && dnf config-manager --set-enabled crb \
    && dnf clean all

# MPI implementations + environment-modules for switching between them
RUN dnf install -y \
    environment-modules \
    openmpi \
    openmpi-devel \
    mpich \
    mpich-devel \
    && dnf clean all

# HDF5: serial and parallel builds for both MPI implementations
RUN dnf install -y \
    hdf5 \
    hdf5-devel \
    hdf5-openmpi \
    hdf5-openmpi-devel \
    hdf5-mpich \
    hdf5-mpich-devel \
    && dnf clean all

# Numerical and physics libraries (GREEN, ALPS, ALPSCore, pySCF prerequisites)
#   - openblas: BLAS/LAPACK (GREEN requires vendor BLAS; OpenBLAS is a good default)
#   - eigen3: required by GREEN >= 3.4.0 and ALPSCore
#   - boost: runtime libs only (1.75) for prebuilt binaries; headers/devel come from the
#     source-built Boost further down
#   - fftw: required by many QMC codes
#   - gmp/gmpxx/mpfr: required by GREEN analytical continuation (Caratheodory) module
#   - libxc: exchange-correlation functionals (pySCF optional but recommended)
RUN dnf install -y \
    openblas \
    openblas-devel \
    eigen3-devel \
    boost \
    fftw \
    fftw-devel \
    fftw-libs \
    gmp \
    gmp-devel \
    mpfr-devel \
    libxc \
    libxc-devel \
    && dnf clean all

# Plotting
RUN dnf install -y \
    grace \
    gnuplot \
    && dnf clean all

# Python scientific stack
# numba, spglib, ase (needed by green-mbtools), jupyter are not in RPM repos — install via pip per-user
RUN dnf install -y \
    python3-numpy \
    python3-scipy \
    python3-h5py \
    python3-mpi4py-openmpi \
    python3-mpi4py-mpich \
    python3-ipython \
    && dnf clean all

# Globus Connect Personal — users authenticate per-account at first run
RUN curl -fsSL \
        "https://downloads.globus.org/globus-connect-personal/linux/stable/globusconnectpersonal-latest.tgz" \
        | tar -xz -C /opt \
    && ln -s /opt/globusconnectpersonal/globusconnectpersonal /usr/local/bin/globusconnectpersonal

# GCC toolsets 13–15 (three latest) — each includes C, C++, and Fortran (gfortran)
# Activate with: source /opt/rh/gcc-toolset-N/enable  or  scl enable gcc-toolset-N bash
RUN dnf install -y \
    gcc-toolset-13 gcc-toolset-13-gcc-gfortran \
    gcc-toolset-14 gcc-toolset-14-gcc-gfortran \
    gcc-toolset-15 gcc-toolset-15-gcc-gfortran \
    && dnf clean all

# Clang/LLVM — CentOS Stream 9 ships one version updated in-place (currently 22.x)
# No parallel versioned installs and no LLVM Fortran (flang) in AppStream
RUN dnf install -y \
    clang \
    clang-devel \
    && dnf clean all

# HTCondor execute node
RUN dnf install -y \
    https://htcss-downloads.chtc.wisc.edu/repo/25.x/htcondor-release-current.el9.noarch.rpm \
    && dnf install -y condor \
    && systemctl enable condor \
    && dnf clean all

# SELinux permissive — condor requires dac_override to manage jobs as different users;
# enforcing mode blocks this and floods the console. Research workstations use auth, not MAC.
RUN sed -i 's/^SELINUX=.*/SELINUX=permissive/' /etc/selinux/config

# CRIU — build latest from source; EPEL 9 ships 3.x but driver >= 570 requires 4.0+
RUN dnf install -y \
        libnl3-devel \
        libcap-devel \
        libaio-devel \
        protobuf-devel \
        protobuf-c-devel \
        protobuf-c-compiler \
        python3-protobuf \
        nftables-devel \
        gnutls-devel \
        libbsd-devel \
        libdrm-devel \
        libnet-devel \
        libuuid-devel \
    && CRIU_TAG=$(git ls-remote --tags https://github.com/checkpoint-restore/criu.git 'v[0-9]*.[0-9]*' \
           | grep -v '\^{}' | awk '{print $2}' | sed 's|refs/tags/||' | sort -V | tail -1) \
    && curl -fsSL \
        "https://github.com/checkpoint-restore/criu/archive/refs/tags/${CRIU_TAG}.tar.gz" \
        | tar -xz -C /tmp \
    && make -C /tmp/criu-${CRIU_TAG#v} -j$(nproc) \
    && make -C /tmp/criu-${CRIU_TAG#v} install-criu \
    && rm -rf /tmp/criu-${CRIU_TAG#v} \
    && dnf clean all

# Printing — CUPS + OpenPrinting PPD database (fallback for printers without
# IPP Everywhere support; the IFT Sharp MX-C358F is provisioned driverlessly,
# see cups-printers.service)
RUN dnf install -y \
    cups \
    cups-client \
    cups-filters \
    foomatic \
    foomatic-db \
    foomatic-db-ppds \
    system-config-printer \
    && systemctl enable cups \
    && dnf clean all

# NVIDIA CUDA repo — module_hotfixes bypasses AppStream modular filtering
RUN dnf config-manager --add-repo \
    https://developer.download.nvidia.com/compute/cuda/repos/rhel9/x86_64/cuda-rhel9.repo \
    && echo 'module_hotfixes=1' >> /etc/yum.repos.d/cuda-rhel9.repo \
    && dnf module disable nvidia-driver -y \
    && dnf clean all

# Latest NVIDIA driver + CUDA toolkit — all from official NVIDIA repo, no version mixing.
# The CUDA toolkit without Nsight Systems/Compute and docs (cuda-toolkit pulls in ~2.5 GB of
# Nsight GUIs; the 50 GB root partition cannot hold image upgrades otherwise): compiler,
# runtime and devel libraries, command-line tools (cuda-gdb, cupti, sanitizer) and NVML headers.
# Only cuda-toolkit has an unversioned name, so the components follow its latest version.
RUN CUDA_VER=$(dnf repoquery -q --latest-limit=1 --qf '%{version}' cuda-toolkit | cut -d. -f1,2 | tr . -) \
    && test -n "${CUDA_VER}" \
    && dnf install -y \
    nvidia-driver \
    nvidia-driver-libs \
    nvidia-driver-cuda \
    cuda-compiler-${CUDA_VER} \
    cuda-libraries-${CUDA_VER} \
    cuda-libraries-devel-${CUDA_VER} \
    cuda-command-line-tools-${CUDA_VER} \
    cuda-nvml-devel-${CUDA_VER} \
    dkms \
    && test -x /usr/local/cuda/bin/nvcc \
    && test -x /usr/local/cuda/bin/cuda-gdb \
    && ! rpm -q nsight-systems nsight-compute >/dev/null \
    && dnf clean all

# Blacklist nouveau before dracut so the rule is embedded in the initramfs.
# Without this, nouveau loads from the initramfs before the real rootfs mounts,
# defeating the modprobe.d blacklist on the live system.
COPY etc/modprobe.d/blacklist-nouveau.conf /etc/modprobe.d/blacklist-nouveau.conf
COPY etc/dracut.conf.d/blacklist-nouveau.conf /etc/dracut.conf.d/blacklist-nouveau.conf
COPY etc/dracut.conf.d/omit-nvidia-initramfs.conf /etc/dracut.conf.d/omit-nvidia-initramfs.conf
COPY etc/dracut.conf.d/ift-workstation-initramfs.conf /etc/dracut.conf.d/ift-workstation-initramfs.conf

# Kernel newer than the base image's. Upstream rebuilds centos-bootc:stream9 irregularly (the Nov 13 2026 base was still
# the newest on Dec 13) and the weekly dnf upgrade below leaves the kernel out, so kernel security fixes can be missing for weeks.
# If the base's kernel is older than KERNEL_MIN, the newest one from the repositories replaces it; otherwise nothing happens.
# Raise KERNEL_MIN when a fix is needed (a new value reruns this layer). 5.14.0-769: NFS2ROOT, CVE-2026-99362 (nfsd, remote root).
# kernel-install is bypassed: its hooks run dracut and dkms, which the next layer does itself. One kernel must remain.
ARG KERNEL_MIN=5.14.0-769.el9
RUN set -eu; \
    OLD=$(rpm -q kernel-core --queryformat '%{VERSION}-%{RELEASE}\n' | sort -V | tail -1); \
    if [ "$(printf '%s\n' "${KERNEL_MIN}" "${OLD}" | sort -V | head -1)" = "${KERNEL_MIN}" ]; then \
        echo "Base kernel ${OLD} is at least ${KERNEL_MIN}"; exit 0; \
    fi; \
    export KERNEL_INSTALL_BYPASS=1; \
    NEW=$(dnf repoquery -q --latest-limit=1 --qf '%{version}-%{release}' kernel-core.x86_64 | sort -V | tail -1); \
    test "$(printf '%s\n' "${KERNEL_MIN}" "${NEW}" | sort -V | head -1)" = "${KERNEL_MIN}"; \
    echo "Kernel ${OLD} -> ${NEW}"; \
    dnf install -y kernel-${NEW} kernel-core-${NEW} kernel-modules-${NEW} kernel-modules-core-${NEW} \
        kernel-devel-${NEW} kernel-devel-matched-${NEW}; \
    dnf upgrade -y kernel-headers kernel-tools kernel-tools-libs; \
    LEFT=$(rpm -qa 'kernel*' | grep -F -- "-${OLD}" || true); \
    if [ -n "${LEFT}" ]; then rpm -e --nodeps ${LEFT}; fi; \
    rm -rf "/usr/lib/modules/${OLD}.x86_64"; \
    depmod -a "${NEW}.x86_64"; \
    test "$(ls /usr/lib/modules)" = "${NEW}.x86_64"; \
    test -s "/usr/lib/modules/${NEW}.x86_64/vmlinuz"; \
    test "$(rpm -q kernel-core | wc -l)" = 1; \
    rpm -q --changelog kernel-core | grep -m1 CVE-2026-99362; \
    rm -rf /boot/*"${OLD}"* /boot/*"${NEW}"*; \
    dnf clean all

# Build NVIDIA kernel module in-image using DKMS. Since driver 615 NVIDIA ships only the open
# kernel module (kmod-nvidia-open-dkms); its DKMS module name is still "nvidia".
# dkms >= 3.4 runs post_transaction="dracut --regenerate-all --force" after install, which fails
# in a container (clevis needs crypt); the initramfs is built explicitly below instead.
# The sed: since 5.14.0-767 CentOS has the renamed dma-buf callback (invalidate_mappings) but still the old function name
# dma_buf_move_notify(); the driver (620.70.06, 620.70.10) derives one from the other and fails to compile. Same function, only
# in UVM's self-test. No effect once the kernel has the new name or NVIDIA changes the line.
RUN sed -i 's/^post_transaction=/#&/' /etc/dkms/framework.conf \
    && KVER=$(rpm -q kernel --queryformat '%{VERSION}-%{RELEASE}.%{ARCH}\n' | sort -V | tail -1) \
    && NVIDIA_VER=$(rpm -q kmod-nvidia-open-dkms --queryformat '%{VERSION}\n') \
    && dnf install -y kernel-devel-${KVER} \
    && { grep -q 'void dma_buf_invalidate_mappings(' /usr/src/kernels/${KVER}/include/linux/dma-buf.h \
         || sed -i 's/^    dma_buf_invalidate_mappings(dmabuf);/    dma_buf_move_notify(dmabuf);/' \
                /usr/src/nvidia-${NVIDIA_VER}/kernel-open/nvidia-uvm/uvm_dmabuf_test.c; } \
    && dkms build nvidia/${NVIDIA_VER} -k ${KVER} \
    && dkms install nvidia/${NVIDIA_VER} -k ${KVER} \
    && find /usr/lib/modules/${KVER} -name "nvidia.ko*" | grep -q . \
    && mkdir -p /tmp/fw-save \
    && find /usr/lib/firmware -maxdepth 1 -mindepth 1 -type d -exec mv {} /tmp/fw-save/ \; \
    && mkdir -p /usr/lib/firmware/i915 \
    && xz -dc /tmp/fw-save/i915/mtl_dmc.bin.xz > /usr/lib/firmware/i915/mtl_dmc.bin \
    && xz -dc /tmp/fw-save/i915/mtl_guc_70.bin.xz > /usr/lib/firmware/i915/mtl_guc_70.bin \
    && dracut --force \
        --omit-drivers 'nouveau nvidia nvidia_drm nvidia_uvm nvidia_modeset' \
        --install '/usr/lib/firmware/i915/mtl_dmc.bin /usr/lib/firmware/i915/mtl_guc_70.bin' \
        /boot/initramfs-${KVER}.img ${KVER} \
    && install -m 0644 /boot/initramfs-${KVER}.img /usr/lib/modules/${KVER}/initramfs.img \
    && lsinitrd /boot/initramfs-${KVER}.img | grep -q 'usr/lib/firmware/i915/mtl_dmc.bin' \
    && lsinitrd /boot/initramfs-${KVER}.img | grep -q 'usr/lib/firmware/i915/mtl_guc_70.bin' \
    && ls -lh /boot/initramfs-${KVER}.img \
    && ls -lh /usr/lib/modules/${KVER}/initramfs.img \
    && rm /usr/lib/firmware/i915/mtl_dmc.bin /usr/lib/firmware/i915/mtl_guc_70.bin \
    && rmdir /usr/lib/firmware/i915 \
    && find /tmp/fw-save -maxdepth 1 -mindepth 1 -exec mv {} /usr/lib/firmware/ \; \
    && rpm -e --nodeps kernel-devel-${KVER} kernel-devel-matched-${KVER} \
    && dnf clean all

# cuda-checkpoint — pre-built binary committed in repo at bin/x86_64_Linux/
RUN curl -fsSL \
        "https://raw.githubusercontent.com/NVIDIA/cuda-checkpoint/main/bin/x86_64_Linux/cuda-checkpoint" \
        -o /usr/local/bin/cuda-checkpoint \
    && chmod 755 /usr/local/bin/cuda-checkpoint

# Diagnostic/optional tools — separate block so additions don't invalidate expensive layers above
RUN dnf config-manager --add-repo https://cli.github.com/packages/rpm/gh-cli.repo \
    && dnf install -y \
    openldap-clients \
    pciutils \
    hwloc \
    grubby \
    gh \
    && dnf clean all

# Firefox browser
RUN dnf install -y firefox && dnf clean all

# Google Chrome — via official Google RPM repo
RUN printf '[google-chrome]\nname=google-chrome\nbaseurl=https://dl.google.com/linux/chrome/rpm/stable/x86_64\nenabled=1\ngpgcheck=1\ngpgkey=https://dl.google.com/linux/linux_signing_key.pub\n' \
        > /etc/yum.repos.d/google-chrome.repo \
    && dnf install -y google-chrome-stable \
    && dnf clean all

# Slack — packagecloud fedora/21 channel; the auto-detect script generates an el/9 URL
# that doesn't exist, so we set the repo file directly.
# gpgcheck=0: Slack's RPM signing key URL has moved and is unreliable; the download
# is over HTTPS from a known source so this is acceptable in a CI build.
RUN printf '[slack]\nname=Slack\nbaseurl=https://packagecloud.io/slacktechnologies/slack/fedora/21/x86_64\nenabled=1\ngpgcheck=0\nrepo_gpgcheck=0\n' \
        > /etc/yum.repos.d/slack.repo \
    && dnf install -y slack \
    && dnf clean all

# Sublime Text — its current RPM is RSA/SHA-256 signed, but the signing key's
# self-signature uses SHA-1. EL9 therefore needs the narrow SHA1 subpolicy only
# while importing that exact key; restore DEFAULT before installing the RPM.
RUN dnf install -y gnupg2 crypto-policies-scripts \
    && install -d -m 700 /tmp/sublime-gnupg \
    && curl -fsSLo /tmp/sublimehq-pub.gpg \
        https://download.sublimetext.com/sublimehq-pub.gpg \
    && GNUPGHOME=/tmp/sublime-gnupg gpg --batch --quiet --no-autostart \
        --import /tmp/sublimehq-pub.gpg \
    && GNUPGHOME=/tmp/sublime-gnupg gpg --batch --quiet --no-autostart \
        --armor --export 1B64279675A4299DCFC70858CA464A9A222D23D0 \
        > /etc/pki/rpm-gpg/RPM-GPG-KEY-sublimehq \
    && test "$(GNUPGHOME=/tmp/sublime-gnupg gpg --batch --no-autostart \
        --show-keys --with-colons \
        /etc/pki/rpm-gpg/RPM-GPG-KEY-sublimehq \
        | awk -F: '$1 == "fpr" { print $10; exit }')" \
        = 1B64279675A4299DCFC70858CA464A9A222D23D0 \
    && test "$(update-crypto-policies --show)" = DEFAULT \
    && update-crypto-policies --set DEFAULT:SHA1 \
    && rpm --import /etc/pki/rpm-gpg/RPM-GPG-KEY-sublimehq \
    && update-crypto-policies --set DEFAULT \
    && printf '[sublime-text]\nname=Sublime Text - x86_64 - stable\nbaseurl=https://download.sublimetext.com/rpm/stable/x86_64\nenabled=1\ngpgcheck=1\ngpgkey=file:///etc/pki/rpm-gpg/RPM-GPG-KEY-sublimehq\n' \
        > /etc/yum.repos.d/sublime-text.repo \
    && dnf install -y sublime-text \
    && dnf clean all \
    && rm -rf /tmp/sublime-gnupg /tmp/sublimehq-pub.gpg

# Element (Matrix client) — tarball from packages.element.io (Element dropped RPM packaging)
RUN curl -fsSL \
        "https://packages.element.io/desktop/install/linux/glibc-x86-64/element-desktop.tar.gz" \
        | tar -xz -C /opt \
    && mv /opt/element-desktop-* /opt/element-desktop \
    && chmod 4755 /opt/element-desktop/chrome-sandbox \
    && curl -fsSLo /opt/element-desktop/element.png \
        "https://raw.githubusercontent.com/element-hq/element-desktop/develop/build/icon.png" \
    && ln -s /opt/element-desktop/element-desktop /usr/local/bin/element-desktop \
    && printf '[Desktop Entry]\nVersion=1.0\nType=Application\nName=Element\nIcon=/opt/element-desktop/element.png\nExec=/opt/element-desktop/element-desktop %%u\nCategories=Network;InstantMessaging;\nTerminal=false\nStartupWMClass=Element\n' \
        > /usr/share/applications/element-desktop.desktop

# GNOME utilities — file manager, viewers, system tools, text editor, keyring UI
RUN dnf install -y \
    nautilus \
    gnome-tweaks \
    evince \
    eog \
    file-roller \
    gnome-calculator \
    gnome-disk-utility \
    gnome-system-monitor \
    baobab \
    gedit \
    seahorse \
    && dnf clean all

# TigerVNC server — remote desktop; managed as a system service via
# /etc/tigervnc/vncserver.users (display -> username mapping), see matrix.tex
RUN dnf install -y \
    tigervnc-server \
    && dnf clean all

# Default VNC desktop resolution — package default is a cramped 1024x768
COPY etc/tigervnc/vncserver-config-defaults /etc/tigervnc/vncserver-config-defaults

# Image processing and PostScript tools
RUN dnf install -y \
    ghostscript \
    ImageMagick \
    && dnf clean all

# CLion — latest stable release, system-wide install in /opt/clion (bundles its own JBR)
RUN CLION_VER=$(curl -fsSL \
        "https://data.services.jetbrains.com/products/releases?code=CL&latest=true&type=release" \
        | python3 -c "import sys,json; print(json.load(sys.stdin)['CL'][0]['version'])") \
    && curl -fsSL "https://download.jetbrains.com/cpp/CLion-${CLION_VER}.tar.gz" \
        | tar -xz -C /opt \
    && mv /opt/clion-${CLION_VER} /opt/clion \
    && ln -s /opt/clion/bin/clion /usr/local/bin/clion \
    && printf '[Desktop Entry]\nVersion=1.0\nType=Application\nName=CLion\nIcon=/opt/clion/bin/clion.svg\nExec=/opt/clion/bin/clion %%f\nCategories=Development;IDE;\nTerminal=false\nStartupWMClass=jetbrains-clion\n' \
        > /usr/share/applications/clion.desktop

# PyCharm Professional — latest stable release, system-wide install in /opt/pycharm
# (bundles its own JBR); requires a JetBrains license to unlock full features
RUN PYCHARM_VER=$(curl -fsSL \
        "https://data.services.jetbrains.com/products/releases?code=PCP&latest=true&type=release" \
        | python3 -c "import sys,json; print(json.load(sys.stdin)['PCP'][0]['version'])") \
    && curl -fsSL "https://download.jetbrains.com/python/pycharm-${PYCHARM_VER}.tar.gz" \
        | tar -xz -C /opt \
    && mv /opt/pycharm-${PYCHARM_VER} /opt/pycharm \
    && ln -s /opt/pycharm/bin/pycharm /usr/local/bin/pycharm \
    && printf '[Desktop Entry]\nVersion=1.0\nType=Application\nName=PyCharm\nIcon=/opt/pycharm/bin/pycharm.svg\nExec=/opt/pycharm/bin/pycharm %%f\nCategories=Development;IDE;\nTerminal=false\nStartupWMClass=jetbrains-pycharm\n' \
        > /usr/share/applications/pycharm.desktop

# Eclipse CDT — C/C++ IDE with CDT, CMake, EGit, and bundled JRE; update tag periodically
# Releases: https://download.eclipse.org/technology/epp/downloads/release/
RUN curl -fsSL \
        "https://download.eclipse.org/technology/epp/downloads/release/2026-06/R/eclipse-cpp-2026-06-R-linux-gtk-x86_64.tar.gz" \
        | tar -xz -C /opt \
    && ln -s /opt/eclipse/eclipse /usr/local/bin/eclipse \
    && printf '[Desktop Entry]\nVersion=1.0\nType=Application\nName=Eclipse CDT\nIcon=/opt/eclipse/icon.xpm\nExec=/opt/eclipse/eclipse\nCategories=Development;IDE;\nTerminal=false\nStartupWMClass=Eclipse\n' \
        > /usr/share/applications/eclipse-cdt.desktop

# Boost 1.92.0 from source — EL9 only ships 1.75 (2020), which is too old for current codes.
# Installed to /usr/local so gcc and CMake find it by default; boost-devel (1.75) is not installed
# to avoid mixing headers. Built with system GCC 11; the C++ ABI is compatible with gcc-toolset-13–15.
# Python components are not built. Releases: https://www.boost.org/releases/
# Boost.MPI is built once per MPI, like Fedora's boost-openmpi/boost-mpich: libboost_mpi and its
# CMake config go into /usr/lib64/{openmpi,mpich}/lib (on the path after `module load mpi/...`);
# the module also prepends CMAKE_PREFIX_PATH so find_package(Boost COMPONENTS mpi) finds it.
# b2 installs dependencies (serialization) next to it; those copies are removed again, except
# BoostDetectToolset, which boost_mpi-config.cmake includes. libboost_mpi uses the /usr/local/lib64 ones.
RUN BOOST_VER=1.92.0 \
    && BOOST_SHA256=5c1d40cb8e19adbf740a4ec2da35b3e58f3f5804b1dce44deb53df72193cbc6c \
    && cd /tmp \
    && curl -fsSLo boost.tar.bz2 \
        "https://archives.boost.io/release/${BOOST_VER}/source/boost_${BOOST_VER//./_}.tar.bz2" \
    && echo "${BOOST_SHA256}  boost.tar.bz2" | sha256sum -c - \
    && tar -xjf boost.tar.bz2 \
    && cd boost_${BOOST_VER//./_} \
    && ./bootstrap.sh --prefix=/usr/local --libdir=/usr/local/lib64 --without-libraries=mpi,python \
    && ./b2 -j"$(nproc)" -d1 variant=release link=shared threading=multi runtime-link=shared install \
    && echo /usr/local/lib64 > /etc/ld.so.conf.d/usr-local-lib64.conf \
    && ldconfig \
    && ./bootstrap.sh --prefix=/usr/local --with-libraries=mpi \
    && for mpi in openmpi mpich; do \
        echo "using mpi : /usr/lib64/${mpi}/bin/mpicxx ;" > /tmp/user-config-${mpi}.jam \
        && ./b2 -j"$(nproc)" -d1 --user-config=/tmp/user-config-${mpi}.jam --build-dir=/tmp/boost-build-${mpi} \
            --prefix=/usr/local --includedir=/usr/local/include --libdir=/usr/lib64/${mpi}/lib \
            variant=release link=shared threading=multi runtime-link=shared install \
        && find /usr/lib64/${mpi}/lib -maxdepth 1 -name 'libboost_*' ! -name 'libboost_mpi*' -delete \
        && find /usr/lib64/${mpi}/lib/cmake -mindepth 1 -maxdepth 1 ! -name 'boost_mpi-*' ! -name 'BoostDetectToolset-*' -exec rm -rf {} + \
        && test -e /usr/lib64/${mpi}/lib/libboost_mpi.so \
        && echo "prepend-path		CMAKE_PREFIX_PATH	/usr/lib64/${mpi}" >> /usr/share/modulefiles/mpi/${mpi}-x86_64 \
        || exit 1; \
    done \
    && cd / && rm -rf /tmp/boost.tar.bz2 /tmp/boost_${BOOST_VER//./_} /tmp/boost-build-* /tmp/user-config-*.jam

# LaTeX — all packages via dnf (AppStream + EPEL); no TUG installer needed.
# texlive-scheme-full is not packaged for CentOS 9, but individual packages cover
# all typical physics paper needs: revtex4 (APS), IEEEtran, siunitx, pgf/tikz,
# bibtex, natbib, beamer, amsmath/fonts, hyperref, and standard font families.
RUN dnf install -y \
    texlive \
    texlive-collection-basic \
    texlive-collection-latex \
    texlive-collection-latexrecommended \
    texlive-collection-fontsrecommended \
    texlive-collection-xetex \
    texlive-revtex4 \
    texlive-IEEEtran \
    texlive-siunitx \
    texlive-pgf \
    texlive-pgfplots \
    texlive-bibtex \
    texlive-natbib \
    texlive-amsmath \
    texlive-amsfonts \
    texlive-amscls \
    texlive-beamer \
    texlive-mathtools \
    texlive-booktabs \
    texlive-hyperref \
    texlive-geometry \
    texlive-caption \
    texlive-subfig \
    texlive-wrapfig \
    texlive-listings \
    texlive-enumitem \
    texlive-fancyhdr \
    texlive-microtype \
    texlive-mhchem \
    texlive-xcolor \
    texlive-multirow \
    texlive-float \
    texlive-tcolorbox \
    texlive-lineno \
    texlive-placeins \
    texlive-appendix \
    texlive-xetex \
    texlive-luatex \
    texlive-dvipng \
    texlive-dvips \
    texlive-epstopdf \
    texlive-cm-super \
    texlive-lm \
    texlive-lm-math \
    texlive-newtx \
    texlive-txfonts \
    && dnf clean all
RUN mkdir -p /var/lib/texmf/web2c \
    && fmtutil-sys --byfmt pdflatex \
    && ln -sf pdftex/pdflatex.fmt /var/lib/texmf/web2c/pdflatex.fmt \
    && mktexlsr /var/lib/texmf

# ntfs-3g — support for NTFS hard drives
RUN dnf install -y ntfs-3g && \
    dnf clean all

# Fonts used by Chromium browsers to display math/emojis:
# stix-fonts : used to display symbols in MathML math equations
# (e.g. math equations rendered on github.com);
#   otherwise certain symbols (such as letters) will be missing.
# google-noto-emoji-color-fonts : colored emojis
RUN dnf install -y stix-fonts \
  google-noto-emoji-color-fonts && \
  dnf clean all

# Python 3.14. Necessary for certain Python scripts that are not compatible with 3.9.
# Ran via separate commands: `python3.14`, etc.
# /usr/bin/python3 remains 3.9: dnf and all python3-* RPMs depend on it.
RUN dnf install -y \
    python3.14 \
    python3.14-pip \
    python3.14-devel \
    && dnf clean all

# Intel i915 firmware ships as .xz in the linux-firmware RPM. CentOS 9's 5.14 kernel
# may not have CONFIG_FW_LOADER_COMPRESS_XZ enabled, so create uncompressed copies.
# Do not use `xz -d`: RPM firmware files have multiple hard links, which xz skips.
RUN find /usr/lib/firmware/i915 -type f -name "*.xz" -exec \
        sh -c 'for source do xz -dc "$source" > "${source%.xz}"; done' sh {} + \
    && test -s /usr/lib/firmware/i915/mtl_dmc.bin \
    && test -s /usr/lib/firmware/i915/mtl_guc_70.bin

# Small config adjustments — at the end to avoid cache churn on expensive layers above
# Keep both the bootc /etc defaults and the immutable unit fallback pointed at GDM.
RUN ln -sf /usr/lib/systemd/system/graphical.target /etc/systemd/system/default.target \
    && ln -sf /usr/lib/systemd/system/gdm.service /etc/systemd/system/display-manager.service \
    && ln -sf graphical.target /usr/lib/systemd/system/default.target \
    && ln -sf gdm.service /usr/lib/systemd/system/display-manager.service

# Small packages added after the big layers, so adding one here does not rebuild them
# (and keeps the bootc upgrade download small on the 50 GB root partitions).
#   - tmux: admin sessions that survive VPN drops
#   - qemu-kvm-core, qemu-img, genisoimage, jq, nftables: GitHub Actions runner VMs (gh-runner-vm)
#   - flatpak: sandboxed desktop apps (users install with --user, see the Flathub COPY below)
RUN dnf install -y \
    tmux \
    qemu-kvm-core \
    qemu-img \
    genisoimage \
    jq \
    nftables \
    flatpak \
    && dnf clean all

# Zabbix agent 2 for the "IFT workstations" dashboard on luttinger-master (no alerts; see the COPY section below).
# 7.0 LTS from the official repository, the version of the server (an agent must not be newer than its server;
# the NVIDIA GPU plugin only exists from 7.2, so the GPU comes from nvidia-smi in ift-zabbix-status). EPEL's zabbix
# packages are excluded, as in ../cluster-image. The zabbix user gets fixed IDs, created before the package (whose
# scriptlet then reuses it) and declared in usr/lib/sysusers.d/ift-zabbix.conf for machines whose /etc/passwd
# differs from the image's. The weekly dnf upgrade below keeps it on the latest 7.0.x.
RUN groupadd -r -g 460 zabbix \
    && useradd -r -u 460 -g 460 -G systemd-journal -c "Zabbix Monitoring System" -d /var/lib/zabbix -s /sbin/nologin zabbix \
    && dnf config-manager --save --setopt=epel.excludepkgs='zabbix*' \
    && dnf install -y https://repo.zabbix.com/zabbix/7.0/rhel/9/x86_64/zabbix-release-7.0-5.el9.noarch.rpm \
    && dnf install -y zabbix-agent2 \
    && dnf clean all \
    && test "$(id -u zabbix):$(id -g zabbix)" = 460:460 \
    && id -nG zabbix | grep -qw systemd-journal

# Network diagnostics: iperf3 (throughput and loss), traceroute and mtr (path and per-hop loss), for tests
# against luttinger-storage (Dec 2026: 12-20% loss of full-size packets routed between storage and the
# workstations made NFS on the homes take ~1 s per operation). Own layer, so the ones above stay cached.
RUN dnf install -y iperf3 traceroute mtr && dnf clean all

# Weekly package updates. The layers above come from the build cache and keep the package
# versions they were built with; this layer reruns whenever UPDATE_STAMP changes (CI passes the
# date of the most recent Sunday), so each week's image carries only the updated packages on
# top. The kernel and the NVIDIA driver stay out: the nvidia module is built by DKMS for the
# image's one kernel above, and a newer kernel here would boot without it. They update when
# the base digest or the NVIDIA/DKMS layers change. NVIDIA's repository is left out entirely: name patterns
# miss packages such as xorg-x11-nvidia, whose update then needs the excluded driver libraries (Nov 2026).
ARG UPDATE_STAMP=none
RUN echo "package update ${UPDATE_STAMP}" \
    && dnf upgrade -y \
        --disablerepo='cuda-rhel9-x86_64' \
        --exclude='kernel*' --exclude='kmod-nvidia*' --exclude='nvidia-*' \
        --exclude='libnvidia*' --exclude='cuda*' --exclude='dkms' \
    && test "$(rpm -q kernel | wc -l)" = 1 \
    && dnf clean all

# ── Config files ────────────────────────────────────────────────────────────
# All COPY instructions are grouped here, after all expensive build layers,
# so that editing a config file does not invalidate the package/build cache.

COPY etc/condor/config.d/00-ift-execute.conf /etc/condor/config.d/00-ift-execute.conf
COPY --chmod=0755 usr/local/libexec/condor-logind-idle /usr/local/libexec/condor-logind-idle
COPY --chmod=0755 usr/local/libexec/condor-gh-runner-state /usr/local/libexec/condor-gh-runner-state
# No secrets in the image (it is public): the pool token is host-local in /etc/condor/tokens.d/ift-pool-token.
RUN mkdir -p /etc/condor/tokens.d \
    && chown root:root /etc/condor/tokens.d \
    && chmod 700 /etc/condor/tokens.d
COPY etc/systemd/system/condor.service.d/10-pool-token.conf /etc/systemd/system/condor.service.d/10-pool-token.conf

# Kernel arguments (bootc reads these from /usr/lib/bootc/kargs.d/ at deployment time)
COPY usr/lib/bootc/kargs.d/audit.toml /usr/lib/bootc/kargs.d/audit.toml
COPY usr/lib/bootc/kargs.d/nvidia.toml /usr/lib/bootc/kargs.d/nvidia.toml
COPY usr/lib/bootc/kargs.d/recovery.toml /usr/lib/bootc/kargs.d/recovery.toml

# HiDPI: 2x scaling for user sessions and GDM login screen
COPY etc/vconsole.conf /etc/vconsole.conf
COPY etc/profile.d/cuda.sh /etc/profile.d/cuda.sh
COPY etc/X11/xorg.conf.d/00-keyboard.conf /etc/X11/xorg.conf.d/00-keyboard.conf
COPY etc/dconf/profile/user /etc/dconf/profile/user
COPY etc/dconf/db/local.d/01-hidpi /etc/dconf/db/local.d/01-hidpi
COPY etc/dconf/db/gdm.d/01-hidpi /etc/dconf/db/gdm.d/01-hidpi
RUN dconf update

COPY etc/polkit-1/rules.d/49-vnc-color-manager.rules /etc/polkit-1/rules.d/49-vnc-color-manager.rules

COPY etc/sudoers.d/egull /etc/sudoers.d/egull
COPY etc/sudoers.d/host-admins /etc/sudoers.d/host-admins
RUN chmod 440 /etc/sudoers.d/egull /etc/sudoers.d/host-admins \
    && visudo --check --file=/etc/sudoers


# No secrets in the image (it is public): the LDAP bind password is host-local in /etc/sssd/conf.d/50-ldap-bind.conf.
COPY etc/sssd/sssd.conf /etc/sssd/sssd.conf
COPY etc/systemd/system/sssd.service.d/10-ldap-bind.conf /etc/systemd/system/sssd.service.d/10-ldap-bind.conf
RUN chmod 600 /etc/sssd/sssd.conf \
    && ! grep -q '^ldap_default_authtok *=' /etc/sssd/sssd.conf \
    && mkdir -p /etc/sssd/conf.d \
    && chown root:sssd /etc/sssd/conf.d \
    && chmod 750 /etc/sssd/conf.d

RUN mkdir -p /etc/exports.d
COPY etc/auto.master /etc/auto.master
COPY etc/auto.master.d/ift-homes.autofs /etc/auto.master.d/ift-homes.autofs
COPY etc/auto.dmj etc/auto.ift1 /etc/
COPY etc/auto.shared_scratch /etc/auto.shared_scratch
COPY etc/exports.d/scratch.exports /etc/exports.d/scratch.exports
RUN mkdir -p /dmj /expo /repo /shared_scratch
# NFSv4 ID mapping domain of the department NAS: without it the NFS homes show every owner as nobody.
COPY etc/idmapd.conf /etc/idmapd.conf
RUN chmod 644 /etc/idmapd.conf && test "$(nfsidmap -d)" = fuw.edu.pl
RUN sed -i 's/^automount:.*/automount: files sss/' /etc/nsswitch.conf \
    || echo 'automount: files sss' >> /etc/nsswitch.conf

# Flathub for the system Flatpak installation. Users (not admins: no system-wide installs) add it
# to their own once: flatpak remote-add --user --if-not-exists flathub /etc/flatpak/remotes.d/flathub.flatpakrepo
COPY etc/flatpak/remotes.d/flathub.flatpakrepo /etc/flatpak/remotes.d/flathub.flatpakrepo

COPY etc/systemd/system/scratch.mount /etc/systemd/system/scratch.mount
COPY etc/systemd/system/scratch-homedirs.service /etc/systemd/system/scratch-homedirs.service
# 32 GiB swap file (= RAM) on /scratch, created on the first boot
COPY --chmod=0755 usr/local/libexec/ift-swapfile /usr/local/libexec/ift-swapfile
COPY etc/systemd/system/ift-swapfile.service /etc/systemd/system/ift-swapfile.service
COPY etc/systemd/system/scratch-swapfile.swap /etc/systemd/system/scratch-swapfile.swap
COPY etc/systemd/system/data.mount /etc/systemd/system/data.mount
COPY etc/systemd/system/data.automount /etc/systemd/system/data.automount
COPY etc/systemd/system/bootc-update.service /etc/systemd/system/bootc-update.service
COPY etc/systemd/system/bootc-update.timer /etc/systemd/system/bootc-update.timer
# Weekly update with automatic rollback: GRUB boot counting, boot check, watchdog
COPY --chmod=0755 usr/local/libexec/ift-update /usr/local/libexec/ift-update
COPY --chmod=0755 usr/local/libexec/ift-boot-check /usr/local/libexec/ift-boot-check
COPY usr/lib/ift/grub-user.cfg /usr/lib/ift/grub-user.cfg
COPY etc/systemd/system/ift-boot-check.service /etc/systemd/system/ift-boot-check.service
COPY usr/lib/systemd/system.conf.d/50-ift-watchdog.conf /usr/lib/systemd/system.conf.d/50-ift-watchdog.conf
COPY etc/systemd/system/cups-printers.service /etc/systemd/system/cups-printers.service

# GitHub Actions runner VMs while the workstation is idle (inert until /etc/gh-runner/app.pem exists)
COPY --chmod=0755 usr/local/libexec/gh-runner-vm /usr/local/libexec/gh-runner-vm
COPY etc/systemd/system/gh-runner-vm.service /etc/systemd/system/gh-runner-vm.service
COPY usr/lib/sysusers.d/gh-runner.conf /usr/lib/sysusers.d/gh-runner.conf
COPY etc/gh-runner/runner.conf /etc/gh-runner/runner.conf
COPY etc/NetworkManager/conf.d/gh-runner.conf /etc/NetworkManager/conf.d/gh-runner.conf

# Zabbix agent 2: active checks to luttinger-master's outside address (the master never connects to the workstations),
# autoregistered by host metadata into the host group "IFT workstations", which gets no alert mails, only the
# dashboard (../cluster_configuration/configs/zabbix/workstations.py). Host name = short host name. Logs to the journal,
# so no file in /var/log/zabbix can end up with a stale owner. Edit the main file in place: agent2 refuses parameters
# defined twice. The build check runs the probe once (no GPU or sessions in the build, but it must yield JSON).
COPY usr/lib/sysusers.d/ift-zabbix.conf /usr/lib/sysusers.d/ift-zabbix.conf
COPY --chmod=0755 usr/local/libexec/ift-zabbix-status /usr/local/libexec/ift-zabbix-status
COPY etc/zabbix/zabbix_agent2.d/ift-workstation.conf /etc/zabbix/zabbix_agent2.d/ift-workstation.conf
COPY etc/systemd/system/zabbix-agent2.service.d/10-wait-for-hostname.conf /etc/systemd/system/zabbix-agent2.service.d/10-wait-for-hostname.conf
RUN f=/etc/zabbix/zabbix_agent2.conf \
    && sed -i -E '/^(Server|ServerActive|Hostname|HostnameItem|HostMetadata|LogType|LogFile)=/d' "$f" \
    && printf '%s\n' '' '# IFT workstations (workstation-image Containerfile)' \
        'Server=10.98.2.2' 'ServerActive=10.98.2.2' 'HostnameItem=system.hostname[shorthost]' \
        'HostMetadata=ift-workstation' 'LogType=system' >> "$f" \
    && for k in Server ServerActive HostnameItem HostMetadata LogType; do test "$(grep -c "^$k=" "$f")" -eq 1; done \
    && ! grep -q '^Hostname=' "$f" \
    && out=$(/usr/local/libexec/ift-zabbix-status) && echo "$out" \
    && jq -e '.gpu.ok == 0 and .data.state == 1' <<<"$out" >/dev/null \
    && zabbix_agent2 -c "$f" -t ift.status | tee /dev/stderr | grep -q '"gpu"'

# Intel I219 (e1000e) transmit hangs under load: TSO/GSO off when udev names the device
COPY usr/lib/systemd/network/98-e1000e-no-tso.link /usr/lib/systemd/network/98-e1000e-no-tso.link

# vncserver@.service ships ordered only After=network.target, so it starts
# seconds after boot -- before autofs/sssd bring up NFS home directories.
# vncsession then can't set up $HOME and Xvnc exits (status 71). Drop-in
# delays it until home dirs and LDAP user lookup are actually available.
COPY etc/systemd/system/vncserver@.service.d/10-wait-for-home.conf /etc/systemd/system/vncserver@.service.d/10-wait-for-home.conf

# File indexer (tracker-miners, pulled in as a weak dependency of gtk3) off for every user. Under systemd it is not
# started by its autostart file (X-GNOME-HiddenUnderSystemd) but D-Bus-activated as the user unit (file chooser,
# Nautilus, shell search); masked units cannot be activated. It crawled the NFS homes, with its database there too,
# and when the NAS was slow its start timed out every 90 s (Nambu, Onsager, Dec 2026). Searches in Nautilus and
# the shell then read the folders directly, without the index.
COPY etc/xdg/autostart/tracker-miner-fs-3.desktop /etc/xdg/autostart/tracker-miner-fs-3.desktop
RUN systemctl --global mask tracker-miner-fs-3.service tracker-extract-3.service \
    && test "$(readlink /etc/systemd/user/tracker-miner-fs-3.service)" = /dev/null

RUN systemctl enable scratch.mount \
    && systemctl enable scratch-homedirs.service \
    && systemctl enable scratch-swapfile.swap \
    && systemctl enable data.automount \
    && systemctl enable bootc-update.timer \
    && systemctl enable ift-boot-check.service \
    && systemctl enable cups-printers.service \
    && systemctl enable gh-runner-vm.service \
    && systemctl enable zabbix-agent2.service \
    && systemctl mask bootc-fetch-apply-updates.timer bootc-fetch-apply-updates.service kdump.service

COPY etc/NetworkManager/conf.d/hostname.conf /etc/NetworkManager/conf.d/hostname.conf

RUN mkdir -p /etc/ssh/authorized_keys.d /etc/ssh/sshd_config.d /root/.ssh /data /scratch
COPY etc/ssh/sshd_config.d/50-ift.conf /etc/ssh/sshd_config.d/50-ift.conf
COPY etc/ssh/authorized_keys.d/egull /etc/ssh/authorized_keys.d/egull
COPY root/.ssh/authorized_keys /root/.ssh/authorized_keys
RUN chmod 644 /etc/ssh/sshd_config.d/50-ift.conf /etc/ssh/authorized_keys.d/egull \
    && chmod 700 /root/.ssh \
    && chmod 600 /root/.ssh/authorized_keys
