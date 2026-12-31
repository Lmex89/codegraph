#!/usr/bin/env bash
# Instala tu fork de CodeGraph como servidor MCP en el repo git actual (el directorio
# donde ejecutás el script, o la raíz del repo si estás en un subdirectorio):
#   - opencode   -> <repo>/opencode.jsonc (o opencode.json si ya existe)
#   - Claude Code-> <repo>/.mcp.json
#
# Antigravity no se configura: solo soporta MCP global (~/.gemini/config/mcp_config.json)
# y no se toca para que CodeGraph quede limitado a este repo.
#
# Uso:
#   cd /ruta/a/tu/repo
#   ./setup-codegraph-project.sh [link-github-de-tu-fork]
#
#   ./setup-codegraph-project.sh https://github.com/Lmex89/codegraph
#   ./setup-codegraph-project.sh git@github.com:Lmex89/codegraph.git
#
# El link de GitHub de tu fork se usa solo si no existe el build local del fork:
# en ese caso clona el fork en ~/.local/share/codegraph-fork y ejecuta npm ci && npm run build.
#
# Variables opcionales:
#   CODEGRAPH_FORK_DIR         clon local del fork (por defecto /home/lmex89/probe/codegraph-fork)
#   CODEGRAPH_FORK_CLONE_DIR   carpeta para clonar el fork si falta el local (por defecto ~/.local/share/codegraph-fork)
#   CODEGRAPH_NODE              binario de node a usar (por defecto: /usr/bin/node o algún `node` del PATH que sirva;
#                                compilar requiere Node 22.12+ y <25, ejecutar desde fuente 22.13+ y <25)

set -euo pipefail

# Requisitos de CodeGraph corrido desde fuente (sin el runtime empaquetado):
# - compilar: devEngines en package.json exige Node >= 22.12.0 (npm 9 no lo valida)
# - ejecutar: node:sqlite sin flag y StatementSync.iterate exigen Node >= 22.13.0
#   (22.5–22.12 necesita --experimental-sqlite y no tiene iterate)
# - ambos: la CLI bloquea Node >= 25 (ver src/bin/node-version-check.ts)
node_version() {
  "$1" -p 'process.versions.node' 2>/dev/null
}

node_version_at_least() {
  local major minor rest
  IFS=. read -r major minor rest <<< "$1"
  [ "$major" -gt "$2" ] || { [ "$major" -eq "$2" ] && [ "$minor" -ge "$3" ]; }
}

node_supported() {
  local bin="$1" version major
  version="$(node_version "$bin")" || return 1
  major="${version%%.*}"
  [ "$major" -lt 25 ] && node_version_at_least "$version" "$2" "$3"
}

DEFAULT_FORK_URL="https://github.com/Lmex89/codegraph"

if [ $# -gt 1 ]; then
  echo "Uso: $0 [link-github-de-tu-fork]" >&2
  exit 1
fi
FORK_URL="${1:-$DEFAULT_FORK_URL}"

# --- Validar y normalizar el link de GitHub del fork ---
link="${FORK_URL%%[?#]*}"
link="${link%/}"
link="${link%.git}"
link="${link%/}"
case "$link" in
  https://github.com/*|http://github.com/*)
    rest="${link#*://github.com/}"
    mode="https"
    ;;
  ssh://git@github.com/*)
    rest="${link#ssh://git@github.com/}"
    mode="ssh-url"
    ;;
  git@github.com:*)
    rest="${link#git@github.com:}"
    mode="ssh"
    ;;
  github.com/*)
    rest="${link#github.com/}"
    mode="https"
    ;;
  *)
    echo "Error: '$FORK_URL' no es un link de GitHub." >&2
    echo "Ejemplos: $0 https://github.com/Lmex89/codegraph" >&2
    echo "          $0 git@github.com:Lmex89/codegraph.git" >&2
    exit 1
    ;;
esac
owner="${rest%%/*}"
repo="${rest#*/}"
repo="${repo%%/*}"
if [ -z "$owner" ] || [ -z "$repo" ]; then
  echo "Error: no pude leer owner/repo de '$FORK_URL'." >&2
  exit 1
fi
case "$mode" in
  ssh) clone_url="git@github.com:$owner/$repo.git" ;;
  ssh-url) clone_url="ssh://git@github.com:$owner/$repo.git" ;;
  *) clone_url="https://github.com/$owner/$repo.git" ;;
esac

# --- Destino: el repo git actual ---
if ! PROJECT="$(git rev-parse --show-toplevel 2>/dev/null)"; then
  echo "Error: no estás dentro de un repo git." >&2
  echo "Entrá al repo destino (cd /ruta/al/repo) y ejecutá de nuevo el script." >&2
  exit 1
fi
PROJECT="$(cd "$PROJECT" && pwd -P)"

# --- Fork: build local o clon desde el link de GitHub ---
FORK_DIR="${CODEGRAPH_FORK_DIR:-/home/lmex89/probe/codegraph-fork}"
CLI="$FORK_DIR/dist/bin/codegraph.js"

if [ ! -f "$CLI" ]; then
  FORK_CLONE_DIR="${CODEGRAPH_FORK_CLONE_DIR:-$HOME/.local/share/codegraph-fork}"
  echo "No hay build local en $FORK_DIR; uso el clon de $FORK_CLONE_DIR"
  if [ -d "$FORK_CLONE_DIR/.git" ]; then
    echo "Usando clon existente: $FORK_CLONE_DIR"
  else
    mkdir -p "$(dirname "$FORK_CLONE_DIR")"
    echo "Clonando $clone_url en $FORK_CLONE_DIR ..."
    if ! git clone "$clone_url" "$FORK_CLONE_DIR"; then
      echo "Error: no se pudo clonar $clone_url" >&2
      exit 1
    fi
  fi
  FORK_DIR="$FORK_CLONE_DIR"
  CLI="$FORK_DIR/dist/bin/codegraph.js"
  if [ ! -f "$CLI" ]; then
    BUILD_NODE="${CODEGRAPH_NODE:-}"
    if [ -z "$BUILD_NODE" ] || [ ! -x "$BUILD_NODE" ]; then BUILD_NODE="/usr/bin/node"; fi
    if [ ! -x "$BUILD_NODE" ]; then BUILD_NODE="$(command -v node 2>/dev/null || true)"; fi
    if [ -z "$BUILD_NODE" ]; then
      echo "Error: no encontré Node para compilar el fork." >&2
      exit 1
    fi
    if ! node_supported "$BUILD_NODE" 22 12; then
      echo "Error: para compilar el fork se requiere Node 22.12+ y <25; $BUILD_NODE es $("$BUILD_NODE" --version 2>/dev/null || echo 'desconocido')." >&2
      echo "Probá: CODEGRAPH_NODE=/ruta/a/node22 $0 \"$FORK_URL\"" >&2
      exit 1
    fi
    echo "Compilando el fork con $BUILD_NODE ($("$BUILD_NODE" --version))..."
    if ! (
      cd "$FORK_DIR"
      export PATH="$(dirname "$BUILD_NODE"):$PATH"
      npm ci
      npm run build
    ); then
      echo "Error: no se pudo compilar el fork clonado desde $clone_url" >&2
      exit 1
    fi
  fi
fi

if [ ! -f "$CLI" ]; then
  echo "Error: no existe $CLI" >&2
  exit 1
fi

if [ -n "$(find "$FORK_DIR/src" -newer "$CLI" -print -quit 2>/dev/null || true)" ]; then
  echo "Aviso: dist/ es más antiguo que src/; si quieres los últimos cambios ejecuta 'npm run build' en $FORK_DIR." >&2
fi

node_has_sqlite() {
  "$1" -e 'const s = require("node:sqlite"); const db = new s.DatabaseSync(":memory:"); if (typeof db.prepare("SELECT 1").iterate !== "function") process.exit(1);' >/dev/null 2>&1
}

is_runnable_node() {
  [ -n "$1" ] && [ -x "$1" ] && node_supported "$1" 22 13 && node_has_sqlite "$1" && "$1" "$CLI" --version >/dev/null 2>&1
}

node_candidates() {
  if [ -n "${CODEGRAPH_NODE:-}" ]; then
    printf '%s\n' "$CODEGRAPH_NODE"
    return
  fi
  printf '%s\n' /usr/bin/node
  type -ap node 2>/dev/null || true
}

NODE_BIN=""
while IFS= read -r candidate; do
  if is_runnable_node "$candidate"; then
    NODE_BIN="$candidate"
    break
  fi
done < <(node_candidates)
if [ -z "$NODE_BIN" ]; then
  echo "Error: no encontré un Node soportado para ejecutar CodeGraph (requiere Node 22.13+ y <25 con node:sqlite)." >&2
  echo "Node en PATH: $(command -v node 2>/dev/null || echo 'ninguno') ($(node --version 2>/dev/null || echo 'desconocido'))" >&2
  echo "Prueba: CODEGRAPH_NODE=/ruta/a/node22 $0 \"$FORK_URL\"" >&2
  exit 1
fi

echo "Proyecto: $PROJECT"
echo "Fork:     $CLI"
echo "Node:     $NODE_BIN ($("$NODE_BIN" --version))"
echo

echo "==> 1/3 Indexando el proyecto"
if [ -f "$PROJECT/.codegraph/codegraph.db" ] || [ -f "$PROJECT/.codegraph-wsl/codegraph.db" ]; then
  "$NODE_BIN" "$CLI" index "$PROJECT"
else
  "$NODE_BIN" "$CLI" init "$PROJECT" --yes
fi

echo
echo "==> 2/3 Configurando opencode y Claude Code (solo este repo)"
"$NODE_BIN" - "$FORK_DIR" "$PROJECT" "$NODE_BIN" "$CLI" <<'NODE'
const fs = require('fs');
const path = require('path');

const [forkDir, project, nodeBin, cli] = process.argv.slice(2);
const { modify, applyEdits, parse } = require(path.join(forkDir, 'node_modules', 'jsonc-parser'));
const formattingOptions = { insertSpaces: true, tabSize: 2, eol: '\n' };
const mcpCommand = [nodeBin, cli, 'serve', '--mcp', '--path', project];

function setPath(text, keys, value) {
  return applyEdits(text, modify(text, keys, value, { formattingOptions }));
}

const parseOptions = { allowTrailingComma: true };

function readText(file, seed) {
  if (!fs.existsSync(file)) return seed;
  const text = fs.readFileSync(file, 'utf8');
  if (!text.trim()) return seed;
  const errors = [];
  parse(text, errors, parseOptions);
  if (errors.length > 0) {
    throw new Error(`${file} no es JSON/JSONC válido; no se modificó`);
  }
  return text;
}

function writeFile(file, text) {
  const before = fs.existsSync(file) ? fs.readFileSync(file, 'utf8') : null;
  if (before === text) {
    console.log(`  = ${file} (sin cambios)`);
    return;
  }
  fs.mkdirSync(path.dirname(file), { recursive: true });
  fs.writeFileSync(file, text, 'utf8');
  console.log(`  ${before === null ? '+' : '~'} ${file}`);
}

try {
  // --- opencode ---
  const opencodeJsonc = path.join(project, 'opencode.jsonc');
  const opencodeJson = path.join(project, 'opencode.json');
  const opencodeFile = fs.existsSync(opencodeJsonc)
    ? opencodeJsonc
    : fs.existsSync(opencodeJson) ? opencodeJson : opencodeJsonc;
  let opencodeText = readText(opencodeFile, '{\n  "$schema": "https://opencode.ai/config.json"\n}\n');
  const opencodeConfig = parse(opencodeText, undefined, parseOptions);
  if (!opencodeConfig || typeof opencodeConfig !== 'object' || !Object.hasOwn(opencodeConfig, '$schema')) {
    opencodeText = setPath(opencodeText, ['$schema'], 'https://opencode.ai/config.json');
  }
  const currentOpencode = opencodeConfig?.mcp?.servers?.codegraph;
  const opencodeEntry = {
    ...(currentOpencode && typeof currentOpencode === 'object' && currentOpencode.type !== 'remote' ? currentOpencode : {}),
    type: 'local',
    command: mcpCommand,
    disabled: false,
    codemode: false,
  };
  opencodeText = setPath(opencodeText, ['mcp', 'servers', 'codegraph'], opencodeEntry);

  // --- Claude Code ---
  const claudeFile = path.join(project, '.mcp.json');
  let claudeText = readText(claudeFile, '{}\n');
  const claudeConfig = parse(claudeText, undefined, parseOptions);
  const currentClaude = claudeConfig?.mcpServers?.codegraph;
  const claudeEntry = {
    ...(currentClaude && typeof currentClaude === 'object' ? currentClaude : {}),
    type: 'stdio',
    command: nodeBin,
    args: mcpCommand.slice(1),
    alwaysLoad: true,
  };
  claudeText = setPath(claudeText, ['mcpServers', 'codegraph'], claudeEntry);

  // Escribe ambos solo después de validar los dos.
  writeFile(opencodeFile, opencodeText);
  writeFile(claudeFile, claudeText);
} catch (err) {
  console.error(`Error: ${err && err.message ? err.message : err}`);
  process.exit(1);
}
NODE

if [ -f "$PROJECT/opencode.jsonc" ]; then
  OPENCODE_FILE="$PROJECT/opencode.jsonc"
elif [ -f "$PROJECT/opencode.json" ]; then
  OPENCODE_FILE="$PROJECT/opencode.json"
else
  OPENCODE_FILE="$PROJECT/opencode.jsonc"
fi

echo
echo "==> 3/3 Resumen"
echo "Listo. CodeGraph configurado solo para este repo: $PROJECT"
echo "  opencode : $OPENCODE_FILE (mcp.servers.codegraph)"
echo "  claude   : $PROJECT/.mcp.json (mcpServers.codegraph)"
echo
echo "Nota: Antigravity no se configuró porque solo soporta MCP global"
echo "(~/.gemini/config/mcp_config.json), que no se tocó."
echo "Si algún día lo querés agregar (queda global, pinneado a este repo):"
echo "  agy mcp add codegraph-$(basename "$PROJECT") $NODE_BIN $CLI serve --mcp --path \"$PROJECT\""
