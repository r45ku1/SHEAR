# Shear pool packs: the static GCC unwinder for a Rust binary (bash, sourced).
#
# static_libgcc DIR   makes DIR afresh, with libgcc_s.a in it: the compiler's static unwinder
#                     (libgcc_eh.a, of the compiler in CC, gcc by default), and prints DIR.
#
# Every ELF Shear builds links libgcc statically (licensing decision 4: a Linux pack fails if
# one needs libgcc_s.so or libstdc++.so). Rust's standard library asks for gcc_s by name, which
# -static-libgcc does not change; given DIR first on its search path (-L native=DIR), a link
# finds the static unwinder under that name. Give it to a binary's own link alone (cargo rustc
# ... -- -L native=DIR): proc-macros and build scripts are shared objects.
static_libgcc() {
  local dir="$1" eh cc="${CC:-gcc}"
  eh="$("${cc}" -print-file-name=libgcc_eh.a)" || return 1
  # A line here names the compiler and the unwinder by their base names alone: a compiler from
  # a toolchain in the builder's home would put that path on the screen.
  case "${eh}" in
    /*) ;;
    *) echo "static_libgcc: ${cc##*/} has no static unwinder (libgcc_eh.a)" >&2; return 1 ;;
  esac
  if [ ! -f "${eh}" ]; then
    echo "static_libgcc: ${eh##*/} is missing (the compiler ${cc##*/} names one that is not there)" >&2
    return 1
  fi
  rm -rf "${dir}"
  mkdir -p "${dir}"
  ln -s "${eh}" "${dir}/libgcc_s.a"
  echo "${dir}"
}
