export AWS_DEFAULT_REGION=us-east-1
export AWS_EC2_METADATA_DISABLED=true
export TF_PLUGIN_CACHE_DIR="${TF_PLUGIN_CACHE_DIR:-$HOME/.terraform.d/plugin-cache}"
mkdir -p "$TF_PLUGIN_CACHE_DIR"

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
STACK="$ROOT/stacks/baseline"
STATE_BUCKET="${STATE_BUCKET:-nsa-tfstate}"
BACKEND_OPTS=()
[ -n "${AWS_ENDPOINT_URL:-}" ] && BACKEND_OPTS=(-backend-config="use_path_style=true")

acct_field() { sed -n "s/^$2: *\"\{0,1\}\([^\"]*\)\"\{0,1\}\$/\1/p" "$ROOT/config/accounts/$1.yaml" | head -1; }

state_key() { echo "baseline/$(acct_field "$1" environment)/$(acct_field "$1" account_id).tfstate"; }

tf() {
  local acct=$1; shift
  local key; key=$(state_key "$acct")
  local dir="$ROOT/.demo/work/$acct"
  mkdir -p "$dir"
  local init_out=/dev/null
  [ -n "${VERBOSE_PLAN:-}" ] && init_out=/dev/stderr
  [ -n "${VERBOSE_PLAN:-}" ] && echo "\$ terraform init -backend-config=bucket=$STATE_BUCKET -backend-config=key=$key" >&2
  TF_DATA_DIR="$dir" terraform -chdir="$STACK" init -input=false -reconfigure -no-color \
    -backend-config="bucket=$STATE_BUCKET" \
    -backend-config="key=$key" \
    -backend-config="use_lockfile=true" "${BACKEND_OPTS[@]}" >"$init_out" || return 1
  [ -n "${VERBOSE_PLAN:-}" ] && echo "\$ terraform $* -var account=$acct${TF_ROLE:+ -var role_name=$TF_ROLE}" >&2
  TF_DATA_DIR="$dir" terraform -chdir="$STACK" "$@" -var "account=$acct" ${TF_ROLE:+-var "role_name=$TF_ROLE"} -input=false -no-color
}
