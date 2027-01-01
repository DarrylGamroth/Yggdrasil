using BinaryBuilder, Pkg
using BinaryBuilderBase

const YGGDRASIL_DIR = "../.."
include(joinpath(YGGDRASIL_DIR, "platforms", "microarchitectures.jl"))

name = "PipeWireAO"
version = v"5.0.3"

sources = [
    GitSource(
        "https://github.com/DarrylGamroth/PipeWireAO.git",
        "b7e9f5c6d214f90b5adac0e939b156e23778c3b2",
    ),
    GitSource(
        "https://github.com/HdrHistogram/HdrHistogram_c.git",
        "30e9ce6ef5dcdc60f9270e1ca03c0966eaaf71d0",
    ),
    DirectorySource("./bundled"),
]

# Package the AO client/core infrastructure without external desktop audio
# bridges or a session manager. Built-in SPA processing remains available to
# the core modules. Runtime module loading happens during setup, before an AO
# worker enters its allocation-free execution path.
script = raw"""
cd ${WORKSPACE}/srcdir/PipeWireAO
atomic_patch -p1 ${WORKSPACE}/srcdir/patches/binarybuilder-compat.patch

# Stage the pinned source and Meson overlay before the offline build.
mv "${WORKSPACE}/srcdir/HdrHistogram_c" subprojects/hdr_histogram
cp subprojects/packagefiles/hdr_histogram/meson.build subprojects/hdr_histogram/

# The march tag selects the artifact but does not add compiler flags. Build
# each x86-64 tier with the corresponding ISA while leaving aarch64 baseline
# to the target toolchain.
ISA_FLAGS=""
if [[ "${march}" == "avx2" ]]; then
    ISA_FLAGS="-mavx2 -mfma"
elif [[ "${march}" == "avx512" ]]; then
    ISA_FLAGS="-mavx512f -mavx512bw"
fi
export CFLAGS="${CFLAGS} ${ISA_FLAGS}"
export CXXFLAGS="${CXXFLAGS} ${ISA_FLAGS}"

meson setup builddir \
    --wrap-mode=nodownload \
    -Dhdr-histogram=embedded \
    --buildtype=release \
    --cross-file=${MESON_TARGET_TOOLCHAIN} \
    --prefix=${prefix} \
    -Dauto_features=disabled \
    -Dexamples=disabled \
    -Dtests=disabled \
    -Dinstalled_tests=disabled \
    -Dpipewire-jack=disabled \
    -Dpipewire-v4l2=disabled \
    -Dpipewire-alsa=disabled \
    -Dalsa=disabled \
    -Dbluez5=disabled \
    -Djack=disabled \
    -Dv4l2=disabled \
    -Dlibcamera=disabled \
    -Daudiomixer=disabled \
    -Dcontrol=disabled \
    -Daudiotestsrc=enabled \
    -Dvideoconvert=enabled \
    -Dvideotestsrc=disabled \
    -Ddbus=disabled \
    -Dflatpak=disabled \
    -Dsession-managers=[] \
    -Dlegacy-rtkit=false \
    -Drlimits-install=false

meson compile -C builddir -j${nproc}
meson install -C builddir
install_license LICENSE
"""

# PipeWireAO is Linux-native. Publish only the AO deployment architectures:
# an aarch64 baseline plus baseline, AVX2, and AVX-512 x86-64 artifacts. Keep
# an untagged x86-64 baseline as a safe fallback for consumers that do not run
# platform augmentation.
platforms = filter(
    p -> Sys.islinux(p) && libc(p) == "glibc" && arch(p) in ("aarch64", "x86_64"),
    supported_platforms(),
)
append!(
    platforms,
    expand_microarchitectures(
        filter(p -> arch(p) == "x86_64", platforms),
        ["x86_64", "avx2", "avx512"],
    ),
)

augment_platform_block = """
    $(MicroArchitectures.augment)
    function augment_platform!(platform::Platform)
        @static if Sys.ARCH === :x86_64
            augment_microarchitecture!(platform)
            # Julia recognizes an intermediate AVX tier, but this package does
            # not publish a distinct AVX artifact. Select the baseline artifact
            # instead of falling through to the untagged compatibility entry.
            platform["march"] == "avx" && (platform["march"] = "x86_64")
        end
        return platform
    end
    """

products = [
    LibraryProduct("libpipewire-ao-5.0", :libpipewire_ao),
    LibraryProduct("libspa-ao", :libspa_ao, "lib/spa-ao-5.0"),
    LibraryProduct(
        "libspa-support",
        :libspa_support,
        "lib/spa-ao-5.0/support";
        dont_dlopen=true,
    ),
]

dependencies = []

init_block = raw"""
ENV["PIPEWIREAO_SPA_PLUGIN_DIR"] = get(ENV, "PIPEWIREAO_SPA_PLUGIN_DIR", joinpath(artifact_dir, "lib", "spa-ao-5.0"))
ENV["PIPEWIREAO_MODULE_DIR"] = get(ENV, "PIPEWIREAO_MODULE_DIR", joinpath(artifact_dir, "lib", "pipewire-ao-5.0"))
ENV["PIPEWIREAO_CONFIG_DIR"] = get(ENV, "PIPEWIREAO_CONFIG_DIR", joinpath(artifact_dir, "share", "pipewire-ao"))
"""

build_tarballs(
    ARGS,
    name,
    version,
    sources,
    script,
    platforms,
    products,
    dependencies;
    init_block,
    augment_platform_block,
    julia_compat="1.10",
    preferred_gcc_version=v"11",
)
