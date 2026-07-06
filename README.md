# Bash SSL Web Server

A lightweight, pure Bash SSL web server with static file serving and command execution via URL routes.

## Features

- **SSL/TLS Support**: Serves content over HTTPS using `socat` and `openssl` certificates
- **Static File Serving**: Serves files from the working directory with MIME type detection
- **Command Execution**: Execute shell commands via `/cmd/<command>` URL route with a whitelist gate
- **HTTP Methods**: Supports GET, POST, HEAD, and OPTIONS
- **URL Decoding**: Properly decodes percent-encoded and `+` characters in paths
- **Path Sanitization**: Prevents directory traversal and cleans dangerous characters
- **Configurable**: Port, max connections, and allowed commands are configurable via variables
- **Logging**: All requests are logged to `server.log`
- **Graceful Shutdown**: `SIGINT` and `SIGTERM` are caught to clean up child processes

## Requirements

- Bash 4.0+
- `socat` (for SSL termination)
- `openssl` (for SSL certificates)
- `netcat` (nc, for accepting connections)
- Standard Unix utilities (`head`, `tail`, `wc`, `find`, `grep`, `sort`, `uniq`, `awk`, `sed`, `date`, `hostname`, `uname`, `mkdir`, `rm`, `cp`, `mv`, `touch`, `chmod`, `chown`, `echo`, `printf`, `test`)

## Quick Start

### 1. Generate a Self-Signed Certificate

```bash
openssl req -x509 -newkey rsa:2048 -keyout server.key -out server.crt -days 365 -nodes -subj "/CN=localhost"
```

### 2. Run the Server

```bash
chmod +x bash_ssl_webserver.sh
./bash_ssl_webserver.sh
```

The server will listen on:
- **HTTPS**: `https://localhost:443`
- **Plaintext (proxy)**: `http://localhost:8080`

### 3. Access the Server

Serve static files by accessing the URL path:

```
https://localhost/index.html
```

Execute commands via the `/cmd/` route:

```
https://localhost/cmd/ls%20-la
```

The command is URL-decoded and then validated against the whitelist before execution with `eval`.

## Configuration

All configuration is at the top of `bash_ssl_webserver.sh` as shell variables:

| Variable | Default | Description |
|---|---|---|
| `PLAIN_PORT` | `8080` | Plaintext port used by the internal netcat loop |
| `SSL_PORT` | `443` | HTTPS port exposed by socat |
| `MAX_CONNECTIONS` | `100` | Maximum number of concurrent/sequential connections |
| `LOGFILE` | `server.log` | Path to the server log file |
| `CERT_FILE` | `./server.crt` | Path to the SSL certificate |
| `KEY_FILE` | `./server.key` | Path to the SSL private key |
| `READ_TIMEOUT` | `5` | Seconds to wait for client data before timing out |
| `ALLOWED_CMDS` | (whitelist) | Space-separated list of commands allowed via `/cmd/` |

## Routing

### Static Files

| URL Path | Behavior |
|---|---|
| `GET /style.css` | Serves `./style_css` from the working directory |
| `GET /image.png` | Serves `./image_png` from the working directory |

File paths are sanitized:
- Leading `/` is removed
- `/` characters are replaced with `_`
- `..` sequences are replaced with `_`
- Control characters are removed

### Command Execution

- **Route**: `GET|POST /cmd/<command>`
- **Example**: `/cmd/date` or `/cmd/cat%20/var/log/syslog`
- Validation: The base command (first word) must be present in `ALLOWED_CMDS`
- Execution: The command is passed to `eval`, so arguments and pipes work
- Output: stdout and stderr are captured and returned as plain text

Example whitelisted commands: **ls, cat, pwd, head, tail, wc, find, grep, sort, uniq, awk, sed, date, hostname, uname, mkdir, rm, cp, mv, touch, chmod, chown, echo, printf, test**

### Error Responses

| Status | Meaning |
|---|---|
| 400 Bad Request | Malformed request line or missing command after `/cmd/` |
| 403 Forbidden | Command is not in the allowed whitelist |
| 404 Not Found | Static file does not exist |
| 405 Method Not Allowed | Unsupported HTTP method |

## Logging

All requests are appended to the server log file (`server.log` by default):

```
2026-07-06 12:00:00 - Starting server on :443 (plaintext :8080)
2026-07-06 12:00:00 - Working directory: /home/user/project
2026-07-06 12:00:05 - [GET] /index.html -> 200
2026-07-06 12:00:10 - [GET] CMD /cmd/ls -la -> 200
```

## Architecture

```
Client
  |
  v
socat (SSL termination, :443)
  |
  v
TCP 127.0.0.1:8080 (bridge)
  |
  v
nc -l -p 8080 (listener)
  |
  v
handle_client() (Bash function)
  |
  +--> /cmd/*  -> eval command -> text/plain response
  +--> *        -> static file lookup -> served or 404
```

## License

This project is licensed under the GNU General Public License v3.0 (GPL-3.0).
See the `LICENSE` file or <https://www.gnu.org/licenses/> for details.

## Author

Copyright (C) 2026  Jan van de Rijt

## Version

v0.3
