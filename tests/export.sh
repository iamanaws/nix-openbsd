# Send the top-level outputs and their closure, then export only missing paths.
set -euo pipefail
url=$1
roots=$2
archive=$(mktemp "$(dirname "$roots")/outputs.XXXXXXXX")
trap 'rm -f "$archive"' EXIT
{
    cat "$roots"
    echo
    nix-store --query --requisites --stdin < "$roots"
} | curl --noproxy '*' -fsS --data-binary @- "$url/missing" |
    nix-store --export --stdin > "$archive"
curl --noproxy '*' -fsS --upload-file "$archive" "$url/outputs.nar"
