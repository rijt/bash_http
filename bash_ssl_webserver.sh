#!/bin/bash
#
#  bash_ssl_webserver.sh - v0.3 : Bash SSL webserver 
#  Copyright (C) 2026  Jan van de Rijt
#
#  This program is free software: you can redistribute it and/or modify
#  it under the terms of the GNU General Public License as published by
#  the Free Software Foundation, either version 3 of the License, or
#  (at your option) any later version.
#
#  This program is distributed in the hope that it will be useful,
#  but WITHOUT ANY WARRANTY; without even the implied warranty of
#  MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
#  GNU General Public License for more details.
#
#  You should have received a copy of the GNU General Public License
#  along with this program. If not, see <https://www.gnu.org/licenses/>.

# ── Configuration ───────────────────────────────────────
PLAIN_PORT="${PORT:-8080}"
SSL_PORT=443
MAX_CONNECTIONS=100
LOGFILE="server.log"
CERT_FILE="./server.crt"
KEY_FILE="./server.key"
WORK_DIR="$(cd "$(dirname "$0")" && pwd)"
READ_TIMEOUT=5

# Allowed commands (whitelist gates eval in cmd/ route)
ALLOWED_CMDS="ls cat pwd head tail wc find grep sort uniq awk sed date hostname uname mkdir rm cp mv touch chmod chown echo printf test"

# ── Logging ─────────────────────────────────────────────
log_msg() {
    printf '%s - %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$1" >> "$LOGFILE"
}

# ── Cleanup on exit ────────────────────────────────────
SOCAT_PID=""
cleanup() {
    [[ -n "$SOCAT_PID" ]] && kill "$SOCAT_PID" 2>/dev/null
    wait "$SOCAT_PID" 2>/dev/null || true
    log_msg "Server stopped."
    exit 0
}
trap cleanup INT TERM

# ── URL decoder ────────────────────────────────────────
url_decode() {
    local raw="$1" out="" i=0 ch hex
    while (( i < ${#raw} )); do
        ch="${raw:i:1}"
        if [[ "$ch" == "%" && ${#raw} -ge $((i + 3)) ]]; then
            hex="${raw:i+1:2}"
            if [[ "$hex" =~ ^[0-9a-fA-F]{2}$ ]]; then
                out+=$(printf "\\x$hex")
                i=$((i + 3))
            else
                out+="$ch"
                i=$((i + 1))
            fi
        elif [[ "$ch" == "+" ]]; then
            out+=" "
            i=$((i + 1))
        else
            out+="$ch"
            i=$((i + 1))
        fi
    done
    printf '%s' "$out"
}

# ── Filename sanitizer ─────────────────────────────────
sanitize_path() {
    local name="$1"
    name="${name#/}"
    name="${name//\//_}"
    name="${name//\.\./_}"
    name="${name//[[:cntrl:]]/}"
    [[ -z "$name" ]] && name="_"
    printf '%s' "$name"
}

# ── MIME type detection ─────────────────────────────────
mime_for() {
    local ext="${1##*.}"
    case "$ext" in
        html|htm) echo "text/html; charset=utf-8" ;;
        css)      echo "text/css" ;;
        js)       echo "application/javascript" ;;
        json)     echo "application/json" ;;
        png)      echo "image/png" ;;
        jpg|jpeg) echo "image/jpeg" ;;
        gif)      echo "image/gif" ;;
        svg)      echo "image/svg+xml" ;;
        txt)      echo "text/plain; charset=utf-8" ;;
        pdf)      echo "application/pdf" ;;
        xml)      echo "application/xml" ;;
        csv)      echo "text/csv" ;;
        ico)      echo "image/x-icon" ;;
        webm)     echo "video/webm" ;;
        mp4)      echo "video/mp4" ;;
        *)        echo "" ;;
    esac
}

# ── Command whitelist check ────────────────────────────
cmd_in_whitelist() {
    local base="${1%% *}"
    for c in $ALLOWED_CMDS; do
        [[ "$base" == "$c" ]] && return 0
    done
    return 1
}

# ── Helpers ────────────────────────────────────────────
send_status() {
    # send_status status_code status_text content_type body
    local body_len=${#4}
    printf "HTTP/1.1 %s %s\r\n" "$1" "$2"
    printf "Content-Type: %s\r\n" "$3"
    printf "Content-Length: %d\r\n" "$body_len"
    printf "Connection: close\r\n"
    printf "Server: bash-ssl-webserver/0.3\r\n"
    printf "\r\n"
    printf '%s' "$4"
}

error_page() {
    # error_page code title
    local body
    body="<html><head><title>$1 $2</title>"
    body+="<style>body{font-family:sans-serif;text-align:center;padding:40px;color:#333}"
    body+="h1{font-size:2em;font-weight:normal}code{background:#f0f0f0;padding:2px 6px;border-radius:3px}"
    body+="</style></head><body>"
    body+="<h1>$1 $2</h1><p>The requested resource was not found.</p>"
    body+="<p><a href='/'>Return to Home</a></p></body></html>"
    send_status "$1" "$2" "text/html; charset=utf-8" "$body"
}

# ── Connection handler ─────────────────────────────────
handle_client() {
    local line first_line method path http_ver header
    local raw_cmd content_type file_path clean_path file_size output

    # ── Read request line ────────────────────────────
    if ! IFS= read -r -t "$READ_TIMEOUT" first_line 2>/dev/null; then
        return 0
    fi

    # Validate: METHOD /path HTTP/x.y
    local regex='^[A-Z]+\/[^ ]*\/HTTP[\/0-9.]+'
    if [[ ! "$first_line" =~ $regex ]]; then
        error_page "400" "Bad Request"
        return 0
    fi

    # Parse method, path, version
    read -r method path http_ver <<< "$first_line"

    # ── Drain remaining request headers ──────────────
    while IFS= read -r -t "$READ_TIMEOUT" header; do
        header="${header%%$'\r'}"
        [[ -z "$header" ]] && break
    done

    # ── URL-decode path ──────────────────────────────
    path="$(url_decode "$path")"

    # ── Method check ─────────────────────────────────
    case "$method" in
        GET|POST|HEAD|OPTIONS) ;;
        *) error_page "405" "Method Not Allowed"; return 0 ;;
    esac

    # ── Route: cmd/<command> ─────────────────────────
    if [[ "$path" == cmd/* ]]; then
        raw_cmd="${path#cmd/}"
        raw_cmd="${raw_cmd#/}"           # fix: strip leading slash after cmd/

        if [[ -z "$raw_cmd" ]]; then
            error_page "400" "Bad Request"
            return 0
        fi

        if ! cmd_in_whitelist "$raw_cmd"; then
            local base="${raw_cmd%% *}"
            send_status "403" "Forbidden" "text/plain" "Command '${base}' not in whitelist."
            log_msg "[${method}] CMD ${path} -> 403 (unauthorized)"
            return 0
        fi

        # Execute command — combine stderr+stdout for visibility
        output=$(eval "$raw_cmd" 2>&1 && true)
        send_status "200" "OK" "text/plain" "$output"
        log_msg "[${method}] CMD ${path} -> 200"

        return 0
    fi

    # ── Route: static file ───────────────────────────
    clean_path="$(sanitize_path "$path")"
    file_path="${WORK_DIR}/${clean_path}"

    if [[ ! -f "$file_path" ]]; then
        error_page "404" "Not Found"
        log_msg "[${method}] ${path} -> 404"
        return 0
    fi

    content_type="$(mime_for "$file_path")"
    [[ -z "$content_type" ]] && content_type="application/octet-stream"
    file_size=$(stat -c%s "$file_path" 2>/dev/null || echo 0)

    if [[ "$method" == "HEAD" ]]; then
        printf "HTTP/1.1 200 OK\r\n"
        printf "Content-Type: %s\r\n" "$content_type"
        printf "Content-Length: %d\r\n" "$file_size"
        printf "Connection: close\r\n"
        printf "Server: bash-ssl-webserver/0.3\r\n"
        printf "\r\n"
        log_msg "[${method}] ${path} -> 200 HEAD"
        return 0
    fi

    # Stream file
    printf "HTTP/1.1 200 OK\r\n"
    printf "Content-Type: %s\r\n" "$content_type"
    printf "Content-Length: %d\r\n" "$file_size"
    printf "Connection: close\r\n"
    printf "Server: bash-ssl-webserver/0.3\r\n"
    printf "\r\n"
    cat "$file_path"
    log_msg "[${method}] ${path} -> 200"
}

# ── Main ───────────────────────────────────────────────

# Check cert/key
if [[ ! -f "$CERT_FILE" ]]; then
    printf 'Error: SSL certificate "%s" not found.\n' "$CERT_FILE" >&2
    exit 1
fi
if [[ ! -f "$KEY_FILE" ]]; then
    printf 'Error: SSL key "%s" not found.\n' "$KEY_FILE" >&2
    exit 1
fi

log_msg "Starting server on :${SSL_PORT} (plaintext :${PLAIN_PORT})"
log_msg "Working directory: ${WORK_DIR}"

connection_num=0

# Start the socat SSL listener
socat openssl-listen:${SSL_PORT},fork,cert=${CERT_FILE},key=${KEY_FILE},reuseaddr \
    tcp:127.0.0.1:${PLAIN_PORT} &
SOCAT_PID=$!

# Main loop — handle up to MAX_CONNECTIONS
while (( connection_num < MAX_CONNECTIONS )); do
    # Pipe plaintext nc stdout to the handler
    { handle_client "$PLAIN_PORT"; } | nc -l -p "$PLAIN_PORT" -q 1
    nc_exit=$?

    connection_num=$((connection_num + 1))

    if (( nc_exit != 0 )); then
        log_msg "nc exited with code ${nc_exit}"
    fi

    print_progress=$(( connection_num % 10 ))
    if [[ "$print_progress" -eq 0 ]]; then
        printf '  connections handled: %d / %d\n' "$connection_num" "$MAX_CONNECTIONS"
    fi
done

wait "$SOCAT_PID" 2>/dev/null || true
cleanup
