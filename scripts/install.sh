#!/usr/bin/env bash
# Install or update MeuDock from the latest GitHub release:
#   curl -fsSL <address of this file> | bash
#
# It downloads the disk image, checks its SHA-256, checks that the app is signed with the certificate
# of the releases, quits a running MeuDock so that Apple's Dock comes back, swaps the app and opens it.
# MeuDock is not notarized by Apple.
# For the tests: MEUDOCK_DEST (folder that holds the app) and MEUDOCK_BASE_URL (repository address).
set -euo pipefail

# SHA-1 of the certificate that signs the releases. Only an app signed with it is installed.
SIGNER="f7812ec28f115034fa4de0bfc2e1d512d9897301"

REPOSITORY="${MEUDOCK_BASE_URL:-https://github.com/LucasRuon/MeuDock}"
APP_ID="com.lucasruon.MeuDock"
EXECUTABLE="/Contents/MacOS/MeuDock"
DEST="${MEUDOCK_DEST:-/Applications}"
APP="${DEST%/}/MeuDock.app"

# State that the cleanup reads.
SUDO=""
LOCK=""
TMP=""
STAGE=""
READY=0      # The new app may have left the staging folder.
COMMITTED=0  # The new app stays.
QUIT=0       # A running MeuDock was told to quit.
RUNNING_BUNDLE=""

# Every message to the person is given twice: English, then Portuguese.
say() {
  case "${LC_ALL:-${LC_MESSAGES:-${LANG:-}}}" in
    pt*) printf '%s\n' "$2" ;;
    *) printf '%s\n' "$1" ;;
  esac
}
info() { say "▸ $1" "▸ $2"; }
warn() { say "$1" "$2" >&2; }
fail() { say "Error: $1" "Erro: $2" >&2; exit 1; }

plist_value() {
  local value
  value="$(plutil -extract "$2" raw "$1/Contents/Info.plist" 2>/dev/null)" || return 1
  printf '%s\n' "$value"
}
is_meudock() { [ "$(plist_value "$1" CFBundleIdentifier)" = "$APP_ID" ]; }
app_version() { plist_value "$1" CFBundleShortVersionString; }
is_version() { [[ "$1" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; }
signed_by_us() {
  $SUDO codesign --verify --deep --strict -R="identifier \"$APP_ID\" and certificate leaf = H\"$SIGNER\"" "$1" 2>/dev/null
}
# What macOS ties the permissions to, and nothing for an app with no signature at all. It fails when the
# signature cannot be read. An ad hoc signature writes it as a comment.
requirement() {
  local output
  if ! output="$($SUDO codesign -d -r- "$1" 2>&1)"; then
    case "$output" in *"not signed at all"*) return 0 ;; *) return 1 ;; esac
  fi
  output="$(printf '%s\n' "$output" | sed -n 's/^#* *designated => //p')"
  [ -n "$output" ] && printf '%s\n' "$output"
}

check_destination() {
  if [ -e "$APP" ] || [ -L "$APP" ]; then
    { [ ! -L "$APP" ] && is_meudock "$APP"; } ||
      fail "There is something else at $APP. It was left untouched." "Há outra coisa em $APP. Nada foi alterado."
  fi
}

# PID and bundle of each running MeuDock app. Agent hooks, the command line and the Dock restorer
# start with "--", and a copy with another identifier is another app: none of them is listed.
running_apps() {
  local pid command padded bundle
  # Only the processes of the person: a MeuDock open in somebody else's session cannot be signalled.
  ps -xww -o pid=,command= | while read -r pid command; do
    padded="$command "
    case "$padded" in /*"$EXECUTABLE "*) ;; *) continue ;; esac
    case "${padded#*"$EXECUTABLE "}" in --*) continue ;; esac
    bundle="${padded%%"$EXECUTABLE "*}"
    if is_meudock "$bundle"; then printf '%s %s\n' "$pid" "$bundle"; fi
  done
}

# SIGTERM is the way out that gives Apple's Dock back, so nothing stronger is ever sent.
quit_running_app() {
  local found pid bundle limit
  found="$(running_apps)"
  [ -n "$found" ] || return 0
  info "Quitting MeuDock…" "Encerrando o MeuDock…"
  QUIT=1
  while read -r pid bundle; do
    RUNNING_BUNDLE="$bundle"
    kill -TERM "$pid" 2>/dev/null || true
  done <<< "$found"
  limit=$((SECONDS + 10))
  while [ "$SECONDS" -lt "$limit" ]; do
    found="$(running_apps)"
    [ -n "$found" ] || return 0
    sleep 0.2
  done
  fail "MeuDock did not quit, so it was not replaced. Quit it from its menu and run the command again." "O MeuDock não encerrou e por isso não foi trocado. Encerre pelo menu dele e rode o comando de novo."
}

# Without the new app, the person gets the one that was running back, and with it the dock.
reopen_previous_app() {
  [ "$QUIT" = 1 ] && [ "$COMMITTED" = 0 ] || return 0
  [ -z "$(running_apps)" ] || return 0
  local previous="$RUNNING_BUNDLE"
  [ -d "$previous" ] || previous="$APP"
  [ -d "$previous" ] || return 0
  open "$previous" || warn "Open MeuDock again from $previous." "Abra o MeuDock de novo em $previous."
}

cleanup() {
  local keep=0
  set +e
  trap '' HUP INT TERM
  if [ -n "$STAGE" ]; then
    if [ "$COMMITTED" = 0 ]; then
      # What is at the destination is ours only once the new app has left the staging folder.
      if [ "$READY" = 1 ] && ! $SUDO test -e "$STAGE/MeuDock.app"; then $SUDO rm -rf "$APP"; fi
      if $SUDO test -e "$STAGE/previous.app"; then
        if [ -e "$APP" ] || [ -L "$APP" ] || ! $SUDO mv "$STAGE/previous.app" "$APP"; then
          keep=1
          warn "The previous app could not go back. It is at $STAGE/previous.app" "O app anterior não pôde voltar ao lugar. Ele está em $STAGE/previous.app"
        fi
      fi
    fi
    [ "$keep" = 1 ] || $SUDO rm -rf "$STAGE"
  fi
  reopen_previous_app
  if [ -n "$TMP" ]; then
    hdiutil detach "$TMP/mount" -quiet -force >/dev/null 2>&1
    rm -rf "$TMP"
  fi
  [ -z "$LOCK" ] || rm -f "$LOCK"
}

check_requirements() {
  local system version arch major
  # As root it would not see the MeuDock that the person has open, and would swap it without quitting it.
  [ "$(id -u)" != 0 ] ||
    fail "Run this command without sudo. It asks for your password if it needs it." "Rode este comando sem sudo. Ele pede a sua senha se precisar."
  system="$(uname -s)"
  arch="$(uname -m)"
  version="$(sw_vers -productVersion 2>/dev/null || true)"
  major="${version%%.*}"
  # A Terminal that Rosetta translates on Apple Silicon calls itself x86_64.
  if [ "$arch" = "x86_64" ] && [ "$(sysctl -n sysctl.proc_translated 2>/dev/null)" = "1" ]; then arch="arm64"; fi
  if [ "$system" != "Darwin" ] || [ "$arch" != "arm64" ] || ! [[ "$major" =~ ^[0-9]+$ ]] || [ "$major" -lt 14 ]; then
    fail "MeuDock needs macOS 14 or later and Apple Silicon. This computer: $system $version, $arch." "O MeuDock precisa do macOS 14 ou mais novo e de Apple Silicon. Este computador: $system $version, $arch."
  fi
}

# One installation at a time for a destination: the link holds the process that is installing. It is not
# in TMPDIR, which differs between the sessions of one person.
take_lock() {
  local path owner place other taken=0
  # Device and inode: one folder may have several paths.
  mkdir -p "$DEST" 2>/dev/null || true
  place="$(/usr/bin/stat -f '%d.%i' "$DEST/" 2>/dev/null)" ||
    fail "Could not open $DEST." "Não foi possível abrir $DEST."
  path="/tmp/$APP_ID.install.$(id -u).$place"
  if ! ln -s "$$" "$path" 2>/dev/null; then
    owner="$(readlink "$path" || true)"
    if kill -0 "$owner" 2>/dev/null; then another_installation; fi
    # Its process is gone. Of all that see this, only the one that makes the second link removes the first.
    ln -s "$$" "$path.$owner" 2>/dev/null || another_installation
    if [ "$(readlink "$path" || true)" = "$owner" ]; then rm -f "$path"; fi
    ln -s "$$" "$path" 2>/dev/null || taken=1
    rm -f "$path.$owner"
    [ "$taken" = 0 ] || another_installation
  fi
  LOCK="$path"
  # Each account has a lock of its own, since in /tmp none can remove what another left behind. With its
  # own in place, each looks at the others: of two that start together, at least one sees the other.
  for other in "/tmp/$APP_ID.install."*".$place"; do
    if [ "$other" != "$path" ] && lock_is_held "$other"; then another_installation; fi
  done
}
# Whether the process that a lock names is running, as the account that made the lock. kill -0 would not
# do: it also fails for a live process of another account.
lock_is_held() {
  local owner account
  owner="$(readlink "$1" 2>/dev/null)" || return 1
  [[ "$owner" =~ ^[0-9]+$ ]] || return 1
  account="$(ps -o uid= -p "$owner" 2>/dev/null | tr -d ' ')"
  [ -n "$account" ] && [ "$account" = "$(/usr/bin/stat -f '%u' "$1" 2>/dev/null)" ]
}
another_installation() {
  fail "Another installation of MeuDock is running." "Outra instalação do MeuDock está em andamento."
}

main() {
  local final_url version current="" now="" had_app=0 changed=0 unreadable=0 old new
  local temporary="${TMPDIR:-/tmp}" dmg downloads expected actual image

  [[ "$SIGNER" =~ ^[0-9a-fA-F]{40}$ ]] ||
    fail "This installer does not name the certificate of the releases. Nothing was installed." "Este instalador não indica o certificado das versões. Nada foi instalado."
  check_requirements
  trap cleanup EXIT
  trap 'exit 1' HUP INT TERM
  take_lock
  check_destination

  # /releases/latest leads to /releases/tag/vX.Y.Z, with no API and its rate limits.
  # No --retry anywhere: with -f, curl then reports success for a download that failed.
  final_url="$(curl -fsSL -o /dev/null -w '%{url_effective}' "$REPOSITORY/releases/latest")" ||
    fail "Could not check the latest release." "Não foi possível consultar a versão mais recente."
  version="${final_url##*/tag/v}"
  is_version "$version" || fail "No release was found." "Nenhuma versão publicada foi encontrada."

  if [ -e "$APP" ]; then
    current="$(app_version "$APP" || true)"
    if is_version "$current"; then
      if [ "$current" != "$version" ] && [ "$(printf '%s\n' "$current" "$version" | sort -V | tail -n 1)" = "$current" ]; then
        info "MeuDock $current at $APP is newer than the latest release ($version). Nothing to do." "O MeuDock $current em $APP é mais novo que a versão publicada ($version). Nada a fazer."
        return 0
      fi
      if [ "$current" = "$version" ] && signed_by_us "$APP"; then
        info "MeuDock $current at $APP is up to date." "O MeuDock $current em $APP já está atualizado."
        return 0
      fi
    fi
  fi

  info "Downloading MeuDock ${version}…" "Baixando o MeuDock ${version}…"
  TMP="$(mktemp -d "${temporary%/}/meudock.XXXXXX")"
  dmg="MeuDock-$version.dmg"
  downloads="$REPOSITORY/releases/download/v$version"
  { curl -fL --progress-bar -o "$TMP/$dmg" "$downloads/$dmg" && [ -s "$TMP/$dmg" ]; } ||
    fail "Could not download $downloads/$dmg" "Não foi possível baixar $downloads/$dmg"
  { curl -fsSL -o "$TMP/$dmg.sha256" "$downloads/$dmg.sha256" && [ -s "$TMP/$dmg.sha256" ]; } ||
    fail "Could not download the checksum of version $version." "Não foi possível baixar a soma de verificação da versão $version."
  expected="$(awk 'NR == 1 {print $1}' "$TMP/$dmg.sha256" | tr 'A-F' 'a-f')"
  actual="$(shasum -a 256 "$TMP/$dmg" | awk '{print $1}')"
  [[ "$expected" =~ ^[0-9a-f]{64}$ ]] && [ "$expected" = "$actual" ] ||
    fail "The download does not match its SHA-256. Nothing was changed." "O arquivo baixado não confere com o SHA-256. Nada foi alterado."

  mkdir "$TMP/mount"
  hdiutil attach "$TMP/$dmg" -nobrowse -readonly -noautoopen -quiet -mountpoint "$TMP/mount" ||
    fail "Could not open the disk image." "Não foi possível abrir a imagem de disco."
  image="$TMP/mount/MeuDock.app"
  { [ ! -L "$image" ] && is_meudock "$image"; } ||
    fail "The disk image does not hold MeuDock." "A imagem de disco não contém o MeuDock."
  [ "$(app_version "$image")" = "$version" ] ||
    fail "The app in the disk image is not version $version." "O app da imagem de disco não é a versão $version."

  # The new app is copied and checked on the volume of the destination, so that the swap is a rename.
  mkdir -p "$DEST"
  [ -w "$DEST" ] || SUDO="sudo"
  STAGE="$($SUDO mktemp -d "${DEST%/}/.meudock.XXXXXX")" ||
    fail "Could not write to $DEST." "Não foi possível gravar em $DEST."
  # Without extended attributes: the Finder ones from the image would break the strict check.
  $SUDO /bin/cp -RX "$image" "$STAGE/MeuDock.app" ||
    fail "Could not copy the app to $DEST." "Não foi possível copiar o app para $DEST."
  signed_by_us "$STAGE/MeuDock.app" ||
    fail "The downloaded app is not signed with the certificate of the MeuDock releases. Nothing was changed." "O app baixado não está assinado com o certificado das versões do MeuDock. Nada foi alterado."
  $SUDO /usr/bin/xattr -dr com.apple.quarantine "$STAGE/MeuDock.app" 2>/dev/null || true

  # The destination may have changed during the download.
  check_destination
  if [ -d "$APP" ]; then
    had_app=1
    now="$(app_version "$APP" || true)"
  fi
  [ "$now" = "$current" ] ||
    fail "$APP changed during the download. Run the command again." "$APP mudou durante o download. Rode o comando de novo."
  if [ "$had_app" = 1 ]; then
    if old="$(requirement "$APP")" && new="$(requirement "$STAGE/MeuDock.app")"; then
      [ "$old" = "$new" ] || changed=1
    else
      unreadable=1
    fi
  fi

  # Everything is checked: only now is the running app asked to quit.
  quit_running_app
  if [ "$had_app" = 1 ]; then
    $SUDO mv "$APP" "$STAGE/previous.app" ||
      fail "Could not move the installed app." "Não foi possível mover o app instalado."
  fi
  { [ ! -e "$APP" ] && [ ! -L "$APP" ]; } ||
    fail "Something else appeared at $APP." "Outra coisa apareceu em $APP."
  READY=1
  $SUDO mv "$STAGE/MeuDock.app" "$APP" ||
    fail "Could not put the new app in place. The previous one stays." "Não foi possível colocar o app novo no lugar. O anterior continua."

  if [ "$changed" = 1 ]; then
    info "The signature of MeuDock changed: macOS will ask for its permissions again." "A assinatura do MeuDock mudou: o macOS vai pedir as permissões dele de novo."
    tccutil reset All "$APP_ID" >/dev/null 2>&1 ||
      warn "Could not clear the old permissions. Remove MeuDock from the lists in System Settings › Privacy & Security." "Não foi possível limpar as permissões antigas. Remova o MeuDock das listas em Ajustes do Sistema › Privacidade e Segurança."
  elif [ "$unreadable" = 1 ]; then
    warn "Could not read the signature of the previous app, so its permissions were left as they are. If macOS does not honor them, remove MeuDock from the lists in System Settings › Privacy & Security." "Não foi possível ler a assinatura do app anterior, por isso as permissões dele não foram alteradas. Se o macOS não as respeitar, remova o MeuDock das listas em Ajustes do Sistema › Privacidade e Segurança."
  fi

  open "$APP" || fail "Could not open $APP." "Não foi possível abrir $APP."
  COMMITTED=1
  info "Installed MeuDock $version at $APP." "MeuDock $version instalado em $APP."
}

# Called on the last line, so that a download cut short runs nothing.
main
