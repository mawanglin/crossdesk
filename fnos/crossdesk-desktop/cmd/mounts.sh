#!/bin/bash
# Sourced by launch.sh. The folders the user granted the app in its fnOS
# settings (TRIM_DATA_ACCESSIBLE_PATHS, ":"-separated) are mounted in the
# sandbox at /mnt/<folder name>, with -2, -3, ... appended when names clash.

# accessible_mounts [SKIP]: one "SOURCE<TAB>/mnt/NAME" line per existing
# directory, each source once, leaving out SKIP (the shared folder, which is
# mounted at ~/Documents already).
accessible_mounts() {
    local skip="${1:-}" path name dest n
    local -a paths=()
    local -A used_dest=() used_src=()
    while [[ "${skip}" == */ ]]; do skip="${skip%/}"; done
    IFS=: read -r -a paths <<< "${TRIM_DATA_ACCESSIBLE_PATHS:-}"
    for path in "${paths[@]}"; do
        while [[ "${path}" == */ ]]; do path="${path%/}"; done
        [ -n "${path}" ] && [ -d "${path}" ] || continue
        [ "${path}" = "${skip}" ] && continue
        [ -n "${used_src[${path}]:-}" ] && continue
        used_src[${path}]=1
        name="${path##*/}"
        name="${name:-folder}"
        case "${name}" in .|..) name=folder ;; esac
        dest="/mnt/${name}"
        n=1
        while [ -n "${used_dest[${dest}]:-}" ]; do
            n=$((n + 1))
            dest="/mnt/${name}-${n}"
        done
        used_dest[${dest}]=1
        printf '%s\t%s\n' "${path}" "${dest}"
    done
}
