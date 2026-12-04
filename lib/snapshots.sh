# Snapper's snapshots of the installed root, read below $SYSROOT: what the
# snapshot picker of the menu lists.
# shellcheck shell=bash

# The tree of the root's Snapper snapshot number $1
snapshot_dir() {
    printf '%s\n' "$SYSROOT/.snapshots/$1/snapshot"
}

# The character of the XML reference $1 (amp, #xFC, #252, ...) into the
# variable named $2. Fails for an unknown or invalid reference.
# shellcheck disable=SC2034 # char_ names the caller's variable
xml_char() {
    local -n char_=$2
    local code
    case $1 in
        amp) char_='&' ;;
        lt) char_='<' ;;
        gt) char_='>' ;;
        quot) char_='"' ;;
        apos) char_="'" ;;
        '#x'*)
            code=${1#'#x'}
            [[ $code =~ ^[[:xdigit:]]{1,6}$ ]] || return 1
            printf -v char_ '%b' "\\U$code"
            ;;
        '#'*)
            code=${1#'#'}
            [[ $code =~ ^[0-9]{1,7}$ ]] || return 1
            printf -v code '%x' "$((10#$code))"
            printf -v char_ '%b' "\\U$code"
            ;;
        *) return 1 ;;
    esac
}

# Text of the XML element content $1: references decoded in one pass, so a
# decoded "&" never starts another reference. Control characters become
# spaces.
xml_text() {
    local rest=$1 out='' ref char LC_ALL=C.UTF-8
    while [[ $rest == *'&'* ]]; do
        out+=${rest%%'&'*}
        rest=${rest#*'&'}
        ref=${rest%%;*}
        if [[ $ref != "$rest" ]] && xml_char "$ref" char; then
            out+=$char
            rest=${rest#*;}
        else
            out+='&'
        fi
    done
    out+=$rest
    printf '%s\n' "${out//[[:cntrl:]]/ }"
}

# Read the elements num, date, type and description of Snapper's info.xml
# $1 into the associative array named $2
# shellcheck disable=SC2034 # info_ names the caller's array
read_snapper_info() {
    local -n info_=$2
    local xml='' key re value
    info_=()
    [[ -r $1 ]] || return 1
    IFS= read -r -d '' xml < "$1" || :
    for key in num date type description; do
        re="<$key>([^<]*)</$key>"
        [[ $xml =~ $re ]] || continue
        value=${BASH_REMATCH[1]}
        if [[ $value == *'&'* || $value == *[[:cntrl:]]* ]]; then
            value=$(xml_text "$value")
        fi
        info_["$key"]=$value
    done
}

# The installed system's time zone for TZ: its /etc/localtime, a link
# resolved inside $SYSROOT. Without the file glibc takes UTC.
target_tz() {
    local link
    if ! link=$(readlink "$SYSROOT/etc/localtime"); then
        printf '%s\n' "$SYSROOT/etc/localtime"
    elif [[ $link == /* ]]; then
        printf '%s\n' "$SYSROOT$link"
    else
        printf '%s\n' "$SYSROOT/etc/$link"
    fi
}

# Snapper's date $2 (UTC, as info.xml holds it) in the time zone $1, the
# local time snapper list shows. Other text comes back unchanged.
local_date() {
    if [[ $2 =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}\ [0-9]{2}:[0-9]{2}:[0-9]{2}$ ]] &&
        TZ=$1 date -d "$2 UTC" '+%Y-%m-%d %H:%M' 2>/dev/null; then
        return 0
    fi
    printf '%s\n' "$2"
}

# Kernels of the system tree $1, the newest first, one line each: version
# and pkgbase, tab-separated. As for mkinitcpio's pacman hook, a kernel is
# usr/lib/modules/<version>/vmlinuz with a pkgbase file next to it.
tree_kernels() {
    local dir pkgbase
    for dir in "$1"/usr/lib/modules/*/; do
        dir=${dir%/}
        [[ -f $dir/vmlinuz && -f $dir/pkgbase ]] || continue
        pkgbase=
        read -r pkgbase < "$dir/pkgbase" || [[ -n $pkgbase ]] || continue
        printf '%s\t%s\n' "${dir##*/}" "$pkgbase"
    done | sort -t $'\t' -k1,1Vr
}

# The kernels of the system tree $1 as the picker and the rollback's
# question show them: "<pkgbase> <version>, ...", the newest first. Empty
# without a kernel.
tree_kernel_list() {
    local kver pkgbase list=
    while IFS=$'\t' read -r kver pkgbase; do
        list+="${list:+, }$pkgbase $kver"
    done < <(tree_kernels "$1")
    printf '%s\n' "$list"
}

# The snapshot picker's entries: the root's Snapper snapshots that hold a
# kernel, newest first. One line each, tab-separated: number, the
# text of the list (number, local date, description), type, description,
# kernels.
snapshot_entries() {
    local tz info num kernels
    local -A snap
    tz=$(target_tz)
    for info in "$SYSROOT"/.snapshots/*/info.xml; do
        num=${info%/info.xml}
        num=${num##*/}
        if [[ ! $num =~ ^[0-9]+$ ]] || ! read_snapper_info "$info" snap; then
            continue
        fi
        kernels=$(tree_kernel_list "${info%/info.xml}/snapshot")
        [[ -n $kernels ]] || continue
        printf '%s\t%-6s %s  %s\t%s\t%s\t%s\n' "$num" "#$num" \
            "$(local_date "$tz" "${snap[date]-}")" "${snap[description]-}" \
            "${snap[type]-}" "${snap[description]-}" "$kernels"
    done | sort -t $'\t' -k1,1nr
}
