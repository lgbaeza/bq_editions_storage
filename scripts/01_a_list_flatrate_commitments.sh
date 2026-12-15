#!/usr/bin/env bash
if [ -z "${BASH_VERSION:-}" ]; then exec /usr/bin/env bash "$0" "$@"; fi
set +o posix; unset POSIXLY_CORRECT
# ==============================================================================
# 01_a_list_flatrate_commitments.sh - Lista todos los capacity commitments
#                                     en todos los proyectos (projects.csv) y
#                                     regiones (regions.csv), indicando si son
#                                     Flat-Rate en la columna is_flat_rate.
# Salida                            : flatrate_commitments.csv
# ==============================================================================
set -euo pipefail
source "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/params.sh"

if [[ ! -f "$PROJECTS_CSV" || ! -f "$REGIONS_CSV" ]]; then
  echo "[ERROR] Faltan ${PROJECTS_CSV} o ${REGIONS_CSV}. Ejecuta primero 00_setup.sh." >&2
  exit 1
fi

echo "admin_project,location,commitment_id,edition,is_flat_rate,slot_count,plan,renewal_plan,state,commitment_start_time,commitment_end_time" > "$COMMITMENTS_CSV"

FOUND=0
FLAT_FOUND=0

while IFS= read -r proj; do
  [[ -z "$proj" ]] && continue
  while IFS= read -r region; do
    [[ -z "$region" ]] && continue

    RAW_COMM=$(bq ls --capacity_commitment --project_id="$proj" --location="$region" --format=json 2>/dev/null || true)
    [[ "$RAW_COMM" != \[* ]] && continue

    while IFS='|' read -r comm_id loc edition is_flat slots plan renewal state start_time end_time; do
      [[ -z "$comm_id" ]] && continue
      echo "${proj},${loc},${comm_id},${edition},${is_flat},${slots},${plan},${renewal},${state},${start_time},${end_time}" >> "$COMMITMENTS_CSV"
      echo "[INFO] Commitment detectado: ${proj}:${loc}.${comm_id} (edition=${edition}, is_flat_rate=${is_flat}, slots=${slots}, plan=${plan}, state=${state})"
      FOUND=$((FOUND + 1))
      [[ "$is_flat" == "true" ]] && FLAT_FOUND=$((FLAT_FOUND + 1))
    done < <(echo "$RAW_COMM" | jq -r '
      .[]
      | (if .isFlatRate != null then .isFlatRate
         else ((.edition // "EDITION_UNSPECIFIED") == "EDITION_UNSPECIFIED" or (.edition // "") == "")
         end) as $is_flat
      | "\(.name | split("/") | last)|\(.name | split("/")[3])|\(.edition // "")|\($is_flat)|\(.slotCount // 0)|\(.plan // "")|\(.renewalPlan // "")|\(.state // "")|\(.commitmentStartTime // "")|\(.commitmentEndTime // "")"
    ')
  done < <(list_csv "$REGIONS_CSV")
done < <(list_csv "$PROJECTS_CSV")

echo "[INFO] Total commitments encontrados: ${FOUND} (Flat-Rate: ${FLAT_FOUND}) -> ${COMMITMENTS_CSV}"
