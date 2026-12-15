#!/usr/bin/env bash
if [ -z "${BASH_VERSION:-}" ]; then exec /usr/bin/env bash "$0" "$@"; fi
set +o posix; unset POSIXLY_CORRECT
# ==============================================================================
# 01_b_list_reservations.sh - Lista todas las reservas de BigQuery y sus asignaciones
#                         en todos los proyectos (projects.csv) y regiones
#                         (regions.csv). Emite una fila por asignación para
#                         permitir separar reservas hacia múltiples destinos
#                         editando editions.csv.
# Salida                : editions.csv
# ==============================================================================
set -euo pipefail
source "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/params.sh"

if [[ ! -f "$PROJECTS_CSV" || ! -f "$REGIONS_CSV" ]]; then
  echo "[ERROR] Faltan ${PROJECTS_CSV} o ${REGIONS_CSV}. Ejecuta primero 00_setup.sh." >&2
  exit 1
fi

echo "source_admin_project,location,flat_rate_reservation,current_slots,assignment_id,assignee,job_type,target_admin_project,target_reservation,target_edition,baseline_slots,autoscale_max_slots,ignore_idle_slots,delete_flat_rate" > "$EDITIONS_CSV"

FOUND_RES=0
FOUND_ASS=0

while IFS= read -r proj; do
  [[ -z "$proj" ]] && continue
  while IFS= read -r region; do
    [[ -z "$region" ]] && continue

    RAW_RES=$(bq ls --reservation --project_id="$proj" --location="$region" --format=json 2>/dev/null || true)
    [[ "$RAW_RES" != \[* ]] && continue

    while IFS='|' read -r res_name loc slots ignore_idle cur_edition; do
      [[ -z "$res_name" ]] && continue
      FOUND_RES=$((FOUND_RES + 1))

      if [[ "$slots" -gt 0 ]]; then
        autoscale_max=$(( (slots + 49) / 50 * 50 ))
      else
        autoscale_max=100
      fi

      RAW_ASS=$(bq ls --reservation_assignment --project_id="$proj" --location="$loc" --format=json "${proj}:${loc}.${res_name}" 2>/dev/null || true)
      ass_count=0
      if [[ "$RAW_ASS" == \[* ]]; then
        ass_count=$(echo "$RAW_ASS" | jq 'length')
      fi

      if [[ "$ass_count" -gt 0 ]]; then
        while IFS='|' read -r ass_id assignee job_type; do
          [[ -z "$ass_id" ]] && continue
          echo "${proj},${loc},${res_name},${slots},${ass_id},${assignee},${job_type},${proj},${res_name}-editions,${TARGET_EDITION},0,${autoscale_max},${ignore_idle},false" >> "$EDITIONS_CSV"
          FOUND_ASS=$((FOUND_ASS + 1))
        done < <(echo "$RAW_ASS" | jq -r '.[] | "\(.name | split("/") | last)|\(.assignee // "")|\(.jobType // "")"')
      else
        echo "${proj},${loc},${res_name},${slots},,,,${proj},${res_name}-editions,${TARGET_EDITION},0,${autoscale_max},${ignore_idle},false" >> "$EDITIONS_CSV"
      fi

      echo "[INFO] Reserva detectada: ${proj}:${loc}.${res_name} (edition=${cur_edition}, slots=${slots}, asignaciones=${ass_count})"
    done < <(echo "$RAW_RES" | jq -r '
      .[]
      | "\(.name | split("/") | last)|\(.name | split("/")[3])|\(.slotCapacity // 0)|\(.ignoreIdleSlots // false)|\(.edition // "EDITION_UNSPECIFIED")"
    ')
  done < <(list_csv "$REGIONS_CSV")
done < <(list_csv "$PROJECTS_CSV")

echo "[INFO] Total reservas: ${FOUND_RES}, total asignaciones listadas: ${FOUND_ASS} -> ${EDITIONS_CSV}"
