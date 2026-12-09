#!/usr/bin/env bash
# Terraform checks: formatting, validation, the rendered cloud-init (valid YAML, carries the setup
# script unchanged, fits OCI's 32,000-byte metadata limit) and schema.yaml matching variables.tf.
# Needs terraform and python3 (PyYAML for the YAML check, if installed).
set -euo pipefail
cd "$(dirname "$0")/.."

echo "== terraform $(terraform version | head -n1)"
terraform fmt -check -recursive -diff
terraform init -backend=false -input=false >/dev/null
terraform validate

echo "== cloud-init"
rendered=$(mktemp)
trap 'rm -f "$rendered"' EXIT
echo 'templatefile("cloud-init.yaml.tftpl", {timezone = "Asia/Kolkata", install_libreoffice = true, extra_packages = "gimp", setup_script_gz_b64 = base64gzip(file("scripts/setup-desktop.sh"))})' |
  terraform console -var tenancy_ocid=x -var region=x -var ssh_public_key=x >"$rendered"
python3 - "$rendered" scripts/setup-desktop.sh <<'EOF'
import base64, gzip, sys
raw = open(sys.argv[1]).read()
# terraform console prints multi-line strings as <<EOT ... EOT
text = raw[raw.index("<<EOT") + 6 : raw.rindex("EOT")] if "<<EOT" in raw else raw
assert text.startswith("#cloud-config"), "rendered cloud-init must start with #cloud-config"
size = len(base64.b64encode(text.encode()))
# OCI caps all instance metadata at 32,000 bytes together, and the SSH key shares it: leave room
# for a 4096-bit RSA key (about 750 bytes) plus the JSON around it.
limit = 32000 - 1024
assert size <= limit, f"user_data is {size} bytes base64; with room for the SSH key it must stay under {limit}"
print(f"user_data: {size} of {limit} bytes (OCI's 32,000-byte metadata limit, less room for the SSH key)")
try:
    import yaml
except ImportError:
    print("PyYAML not installed: skipped the YAML parse")
    sys.exit(0)
doc = yaml.safe_load(text)
files = {f["path"]: f for f in doc["write_files"]}
script_file = files["/usr/local/sbin/setup-desktop.sh"]
assert script_file["encoding"] == "gz+b64", "the setup script should be embedded gzipped"
script = gzip.decompress(base64.b64decode(script_file["content"])).decode()
assert script == open(sys.argv[2]).read(), "setup script in user_data differs from the file"
assert "INSTALL_LIBREOFFICE=\"true\"" in files["/etc/desktop-setup.env"]["content"]
print("cloud-init YAML ok; setup script embedded unchanged")
EOF

echo "== allowed_rdp_cidrs"
tfc() { echo "$2" | terraform console -var tenancy_ocid=x -var region=x -var ssh_public_key=x -var "allowed_rdp_cidrs=$1" 2>&1; }
got=$(tfc " 203.0.113.7 , 198.51.100.0/24,," 'jsonencode(local.rdp_cidrs)')
[ "$got" = '"[\"203.0.113.7/32\",\"198.51.100.0/24\"]"' ] || { echo "rdp_cidrs parsing: got $got"; exit 1; }
[ "$(tfc "" 'length(local.rdp_cidrs)')" = 0 ] || { echo "empty allowlist should give no rules"; exit 1; }
for bad in 0.0.0.0/0 10.0.0.0/8 10.1.0.0/15 example.com 2001:db8::/32 "203.0.113.7, 300.1.1.1" \
  203.0.113.7/24 010.0.0.1 198.51.100.0/024 198.51.100.0/24/8; do
  out=$(tfc "$bad" 'local.rdp_cidrs' || true) # capture first: grep -q would cut terraform off (pipefail)
  case $out in *"Use IPv4 addresses"*) ;; *) echo "allowed_rdp_cidrs should reject '$bad'"; exit 1 ;; esac
done
for good in 203.0.113.7/32 10.1.0.0/16 "198.51.100.0/24, 203.0.113.7"; do
  out=$(tfc "$good" 'length(local.rdp_cidrs)' || true)
  case $out in *"Use IPv4 addresses"*) echo "allowed_rdp_cidrs should accept '$good'"; exit 1 ;; esac
done
echo "parsing and validation ok"

echo "== schema.yaml vs variables.tf"
python3 - <<'EOF'
import re
tf = set(re.findall(r'^variable "([a-z0-9_]+)"', open("variables.tf").read(), re.M))
schema = open("schema.yaml").read()
section = schema[schema.index("\nvariables:\n"):]
described = set(re.findall(r"^  ([a-z0-9_]+):\s*$", section, re.M))
grouped = set(re.findall(r"^      - ([a-z0-9_]+)\s*$", schema[:schema.index("\nvariables:\n")], re.M))
problems = []
if grouped - tf: problems.append(f"in schema groups but not variables.tf: {sorted(grouped - tf)}")
if tf - grouped: problems.append(f"in variables.tf but missing from schema groups: {sorted(tf - grouped)}")
if described - tf: problems.append(f"described in schema but not in variables.tf: {sorted(described - tf)}")
hidden = {"tenancy_ocid", "region"}  # filled in by Resource Manager
if tf - described - hidden: problems.append(f"no form field in schema.yaml: {sorted(tf - described - hidden)}")
assert not problems, "\n".join(problems)
print(f"{len(tf)} variables; schema.yaml matches")
EOF
