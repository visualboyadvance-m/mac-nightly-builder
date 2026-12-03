#!/bin/sh

set -e

unset LANG LC_COLLATE LC_CTYPE LC_MESSAGES LC_MONETARY LC_NUMERIC LC_TIME LC_ALL
export LC_ALL=C
export TZ=UTC

export BUILDER_CHECKOUT=$HOME/source/repos/mac-builder-visualboyadvance-m
export CHECKOUT=$HOME/source/repos/nightly-visualboyadvance-m
export BUILD_ROOT_SUFFIX=-nightly
# Makes the online updater check the nightly server instead of appcast.xml.
export PROJECT_ARGS="-DNIGHTLY_BUILD=TRUE"

arch=$(uname -m)
if [ "$arch" = arm64 ]; then
    arch=$(echo "$arch" | tr 'a-z' 'A-Z')
fi

mkdir -p ~/logs

# Once the log passes LOG_MAX_KB, move it aside as builder-<UTC stamp>.log
# and gzip it, then delete compressed logs not written to in LOG_KEEP_DAYS.
# gzip keeps the original's mtime, so the age counted is that of the last
# line logged, not of the rotation.
#
# launchd runs this with zsh, not sh: nothing here may rely on word splitting
# or on a glob that can match nothing.
LOG_MAX_KB=${LOG_MAX_KB:-20480}
LOG_KEEP_DAYS=${LOG_KEEP_DAYS:-90}

rotate_log() {
    rotate_log_file=$1
    rotate_log_base=${rotate_log_file%.log}

    if [ -f "$rotate_log_file" ] \
       && [ "$(wc -c < "$rotate_log_file" | tr -d ' ')" -gt $((LOG_MAX_KB * 1024)) ]; then
        rotate_log_old=$rotate_log_base-$(date +%Y%m%d-%H%M%S).log

        mv "$rotate_log_file" "$rotate_log_old"

        # Uncompressed is still a rotation, so a gzip failure is not fatal.
        gzip "$rotate_log_old" && rotate_log_old=$rotate_log_old.gz || :

        echo "INFO: Rotated previous log to $rotate_log_old." >> "$rotate_log_file"
    fi

    find "$(dirname "$rotate_log_file")" -type f \
        -name "$(basename "$rotate_log_base")-*.log.gz" \
        -mtime +"$LOG_KEEP_DAYS" -exec rm -f {} + || :
}

rotate_log ~/logs/builder.log

case "$1" in
    *f*)
        force=1
        ;;
esac

{
    date

    cd "$CHECKOUT"

    git fetch --all --prune

    head=$(git rev-parse --short HEAD)
    current=$(git rev-parse --short origin/master)

    sources_changed=$(
        git diff --name-only "${head}..${current}" \
            | grep -cE 'cmake|CMake|\.(c|cpp|h|in|xrc|xml|rc|cmd|xpm|ico|icns|png|svg)$' || : \
    )

    translations_changed=$(
        git diff --name-only "${head}..${current}" \
            | grep -cE 'cmake|CMake|\.po$' || : \
    )

    # Write date and time for beginning of check/build.
    date

    if [ -z "$force" ] && [ "$sources_changed" -eq 0 ] && [ "$translations_changed" -eq 0 ]; then
        echo 'INFO: No changes to build.'
        exit 0
    fi
    git pull --rebase

    # Unlock login keychain for codesigning certificate.
    security unlock-keychain -p "$(cat ~/.login-keychain-password)" login.keychain || :

    cd "$BUILDER_CHECKOUT"
    git pull --rebase

    cd ~

    if ! [ -f ~/.vbam_dont_build_arm64 ]; then
        /bin/zsh $BUILDER_CHECKOUT/tools/macOS/builder -arm64
    fi

    if ! [ -f ~/.vbam_dont_build_intel ]; then
        /bin/zsh $BUILDER_CHECKOUT/tools/macOS/builder -intel
    fi

    # Reset the .pot file after build, it can block later pulls.
    cd "$CHECKOUT"
    git checkout -f HEAD -- po/wxvbam/wxvbam.pot

    cd ~
    rm -rf ~/nightly-stage
    mkdir -p ~/nightly-stage

    cp ~/vbam-build-mac-*$BUILD_ROOT_SUFFIX/project/release/*.zip \
        ~/nightly-stage

    cd ~/nightly-stage
    for z in *.zip; do
        printf '%s\n%s\n' "put $z" "chmod 664 $z" | sftp sftpuser@posixsh.org:nightly.visualboyadvance-m.org/
    done

} 2>&1 | tee -a ~/logs/builder.log

# vim:sw=4 et ft=sh:
