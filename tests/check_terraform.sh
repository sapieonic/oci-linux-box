#!/usr/bin/env bash
# Terraform checks: formatting, validation, the rendered cloud-init (valid YAML, carries the setup
# script unchanged, fits OCI's 32 KB user_data limit) and schema.yaml matching variables.tf.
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
echo 'templatefile("cloud-init.yaml.tftpl", {timezone = "Asia/Kolkata", install_libreoffice = true, extra_packages = "gimp", setup_script_b64 = filebase64("scripts/setup-desktop.sh")})' |
  terraform console -var tenancy_ocid=x -var region=x -var ssh_public_key=x >"$rendered"
python3 - "$rendered" scripts/setup-desktop.sh <<'EOF'
import base64, sys
raw = open(sys.argv[1]).read()
# terraform console prints multi-line strings as <<EOT ... EOT
text = raw[raw.index("<<EOT") + 6 : raw.rindex("EOT")] if "<<EOT" in raw else raw
assert text.startswith("#cloud-config"), "rendered cloud-init must start with #cloud-config"
size = len(base64.b64encode(text.encode()))
assert size < 32768, f"user_data is {size} bytes base64; OCI allows 32768"
print(f"user_data: {size} of 32768 bytes")
try:
    import yaml
except ImportError:
    print("PyYAML not installed: skipped the YAML parse")
    sys.exit(0)
doc = yaml.safe_load(text)
files = {f["path"]: f for f in doc["write_files"]}
script = base64.b64decode(files["/usr/local/sbin/setup-desktop.sh"]["content"]).decode()
assert script == open(sys.argv[2]).read(), "setup script in user_data differs from the file"
assert "INSTALL_LIBREOFFICE=\"true\"" in files["/etc/desktop-setup.env"]["content"]
print("cloud-init YAML ok; setup script embedded unchanged")
EOF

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
