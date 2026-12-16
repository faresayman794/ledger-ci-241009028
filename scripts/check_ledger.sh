#!/usr/bin/env bash
set -uo pipefail

failures=0

check_structure() {
  echo "[1/5] Checking repository structure..."
  local required_dirs=("batches" "scripts" "tests" "tests/sample_batches")
  local dir
  for dir in "${required_dirs[@]}"; do
    if [[ ! -d "$dir" ]]; then
      echo "FAIL: Missing required directory: $dir" >&2
      failures=$((failures + 1))
    fi
  done

  if [[ ! -f "tests/expected_output.txt" ]]; then
    echo "FAIL: Missing required file: tests/expected_output.txt" >&2
    failures=$((failures + 1))
  fi
}

check_scripts() {
  echo "[2/5] Checking Bash scripts..."
  shopt -s nullglob
  local scripts=("scripts"/*.sh)
  shopt -u nullglob

  if (( ${#scripts[@]} == 0 )); then
    echo "FAIL: No shell scripts found in scripts/" >&2
    failures=$((failures + 1))
    return
  fi

  local script first_line
  for script in "${scripts[@]}"; do
    IFS= read -r first_line < "$script" || first_line=""
    first_line="${first_line%$'\r'}"
    if [[ "$first_line" != "#!/usr/bin/env bash" ]]; then
      echo "FAIL: Missing or invalid shebang in $script (found: '$first_line')" >&2
      failures=$((failures + 1))
    fi

    if [[ ! -x "$script" ]]; then
      echo "FAIL: Script is not executable: $script" >&2
      failures=$((failures + 1))
    fi

    if ! bash -n "$script"; then
      echo "FAIL: Syntax check failed for $script" >&2
      failures=$((failures + 1))
    fi
  done
}

check_secrets() {
  echo "[3/5] Scanning for hardcoded secrets..."
  local matches status
  matches="$(grep -rnE --exclude="check_ledger.sh" "(CARD_NUMBER=|CVV=|SECRET_KEY=)" batches scripts 2>&1)"
  status=$?
  if (( status == 0 )); then
    echo "FAIL: Potential hardcoded secrets detected:" >&2
    echo "$matches" >&2
    failures=$((failures + 1))
  elif (( status > 1 )); then
    echo "FAIL: Secret scan encountered an error:" >&2
    echo "$matches" >&2
    failures=$((failures + 1))
  fi
}

check_batches() {
  echo "[4/5] Validating batch CSV files..."
  shopt -s nullglob
  local csv_files=("batches"/*.csv "tests/sample_batches"/*.csv)
  local main_csv_files=("batches"/*.csv)
  shopt -u nullglob

  if (( ${#main_csv_files[@]} == 0 )); then
    echo "FAIL: No CSV files found in batches/" >&2
    failures=$((failures + 1))
    return
  fi

  local csv_file line line_num commas tx_id category status amount
  for csv_file in "${csv_files[@]}"; do
    if [[ ! -s "$csv_file" ]]; then
      echo "FAIL: CSV file is empty: $csv_file" >&2
      failures=$((failures + 1))
      continue
    fi

    line_num=0
    while IFS= read -r line || [[ -n "$line" ]]; do
      line_num=$((line_num + 1))
      if [[ "$line" == *$'\r'* ]]; then
        echo "FAIL: $csv_file:$line_num contains CR (CRLF line ending)" >&2
        failures=$((failures + 1))
        continue
      fi

      commas="${line//[^,]/}"
      if (( ${#commas} != 3 )); then
        echo "FAIL: $csv_file:$line_num must have exactly 4 columns" >&2
        failures=$((failures + 1))
        continue
      fi

      IFS=, read -r tx_id category status amount <<< "$line"

      if [[ -z "$tx_id" || -z "$category" ]]; then
        echo "FAIL: $csv_file:$line_num has empty transaction ID or category" >&2
        failures=$((failures + 1))
      fi

      if [[ "$status" != "APPROVED" && "$status" != "DECLINED" && "$status" != "FLAGGED" ]]; then
        echo "FAIL: $csv_file:$line_num has invalid status '$status'" >&2
        failures=$((failures + 1))
      fi

      if [[ ! "$amount" =~ ^[1-9][0-9]*$ ]]; then
        echo "FAIL: $csv_file:$line_num has invalid amount '$amount' (must be positive integer)" >&2
        failures=$((failures + 1))
      fi
    done < "$csv_file"
  done
}

check_functional_test() {
  echo "[5/5] Running functional diff test..."
  if [[ ! -x "scripts/generate_ledger.sh" ]]; then
    echo "FAIL: scripts/generate_ledger.sh is not executable" >&2
    failures=$((failures + 1))
    return
  fi

  if ! ./scripts/generate_ledger.sh tests/sample_batches >/dev/null 2>&1; then
    echo "FAIL: generate_ledger.sh failed on tests/sample_batches" >&2
    failures=$((failures + 1))
    return
  fi

  if ! diff -u tests/expected_output.txt <(./scripts/generate_ledger.sh tests/sample_batches); then
    echo "FAIL: Generator output does not match tests/expected_output.txt" >&2
    failures=$((failures + 1))
  fi
}

check_structure
check_scripts
check_secrets
check_batches
check_functional_test

if (( failures == 0 )); then
  echo "ALL CHECKS PASSED (0 failures)."
  exit 0
else
  echo "QUALITY GATE FAILED ($failures failure(s))." >&2
  exit 1
fi
