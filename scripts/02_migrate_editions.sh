#!/usr/bin/env bash
if [ -z "${BASH_VERSION:-}" ]; then exec /usr/bin/env bash "$0" "$@"; fi
set +o posix; unset POSIXLY_CORRECT
# ==============================================================================
# 02_migrate_editions.sh - Migra reservas Flat-Rate hacia el target_admin_project
#                          y configuración validados manualmente en editions.csv.
# Salida                 : editions_migration_results.csv
# ==============================================================================
set -euo pipefail
source "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/params.sh"
[[ "${1:-}" == "--dry-run" ]] && DRY_RUN="true"

if [[ ! -f "$EDITIONS_CSV" ]]; then
  echo "[ERROR] No existe ${EDITIONS_CSV}. Ejecuta 01_b_list_reservations.sh y valida el archivo." >&2
  exit 1
fi

echo "timestamp_utc,source_admin_project,target_admin_project,location,flat_rate_reservation,target_reservation,target_edition,assignment_id,status" > "$EDITIONS_RESULTS_CSV"

TMP_STATE_DIR=$(mktemp -d)
trap 'rm -rf "$TMP_STATE_DIR"' EXIT
CREATED_TARGETS_FILE="${TMP_STATE_DIR}/targets.txt"
SRC_RES_LIST="${TMP_STATE_DIR}/sources.txt"
SRC_ERR_FILE="${TMP_STATE_DIR}/src_errors.txt"
touch "$CREATED_TARGETS_FILE" "$SRC_RES_LIST" "$SRC_ERR_FILE"

FAILED=0
COUNT=0

while IFS=',' read -r src_admin loc flat_res _ ass_id assignee job_type dst_admin target_res edition base_slots max_slots idle del_flat || [[ -n "${src_admin:-}" ]]; do
  src_admin=$(echo "${src_admin:-}" | tr -d '\r"' | xargs)
  [[ -z "$src_admin" || "$src_admin" == "source_admin_project" ]] && continue

  loc=$(echo "$loc" | tr -d '\r"' | xargs)
  flat_res=$(echo "$flat_res" | tr -d '\r"' | xargs)
  ass_id=$(echo "${ass_id:-}" | tr -d '\r"' | xargs)
  assignee=$(echo "${assignee:-}" | tr -d '\r"' | xargs)
  job_type=$(echo "${job_type:-}" | tr -d '\r"' | xargs)
  dst_admin=$(echo "${dst_admin:-$src_admin}" | tr -d '\r"' | xargs)
  target_res=$(echo "$target_res" | tr -d '\r"' | xargs)
  edition=$(echo "${edition:-$TARGET_EDITION}" | tr -d '\r"' | tr '[:lower:]' '[:upper:]' | xargs)
  base_slots=$(echo "${base_slots:-0}" | tr -d '\r"' | xargs)
  max_slots=$(echo "${max_slots:-0}" | tr -d '\r"' | xargs)
  idle=$(echo "${idle:-false}" | tr -d '\r"' | tr '[:upper:]' '[:lower:]' | xargs)
  del_flat=$(echo "${del_flat:-false}" | tr -d '\r"' | tr '[:upper:]' '[:lower:]' | xargs)

  COUNT=$((COUNT + 1))
  TS=$(date -u +"%Y-%m-%dT%H:%M:%SZ")
  SRC_KEY="${src_admin}|${loc}|${flat_res}"
  TGT_KEY="${dst_admin}|${loc}|${target_res}"

  grep -qxF "$SRC_KEY" "$SRC_RES_LIST" || echo "$SRC_KEY" >> "$SRC_RES_LIST"

  if [[ "$dst_admin" == "$src_admin" && "$target_res" == "$flat_res" ]]; then
    echo "[ERROR] En el mismo proyecto (${dst_admin}), target_reservation debe ser distinto de flat_rate_reservation (${flat_res})." >&2
    echo "$SRC_KEY" >> "$SRC_ERR_FILE"
    echo "${TS},${src_admin},${dst_admin},${loc},${flat_res},${target_res},${edition},${ass_id},FAILED" >> "$EDITIONS_RESULTS_CSV"
    FAILED=$((FAILED + 1))
    continue
  fi

  # 1. Crear o actualizar la reserva Editions en target_admin_project (una vez por destino único)
  if ! grep -q "^${TGT_KEY}|" "$CREATED_TARGETS_FILE"; then
    FLAGS=(--project_id="$dst_admin" --location="$loc" --slots="$base_slots" --ignore_idle_slots="$idle")
    [[ "$max_slots" -gt 0 ]] && FLAGS+=(--autoscale_max_slots="$max_slots")

    if [[ "$DRY_RUN" == "true" ]]; then
      echo "[DRY-RUN] bq mk --reservation --edition=${edition} ${FLAGS[*]} ${target_res}"
      echo "${TGT_KEY}|OK" >> "$CREATED_TARGETS_FILE"
    elif bq show --reservation --project_id="$dst_admin" --location="$loc" "$target_res" >/dev/null 2>&1; then
      if bq update --reservation "${FLAGS[@]}" "$target_res"; then
        echo "${TGT_KEY}|OK" >> "$CREATED_TARGETS_FILE"
      else
        echo "${TGT_KEY}|FAIL" >> "$CREATED_TARGETS_FILE"
      fi
    elif bq mk --reservation --edition="$edition" "${FLAGS[@]}" "$target_res"; then
      echo "${TGT_KEY}|OK" >> "$CREATED_TARGETS_FILE"
    else
      echo "${TGT_KEY}|FAIL" >> "$CREATED_TARGETS_FILE"
    fi
  fi

  if grep -qxF "${TGT_KEY}|FAIL" "$CREATED_TARGETS_FILE"; then
    echo "$SRC_KEY" >> "$SRC_ERR_FILE"
    echo "${TS},${src_admin},${dst_admin},${loc},${flat_res},${target_res},${edition},${ass_id},FAILED" >> "$EDITIONS_RESULTS_CSV"
    FAILED=$((FAILED + 1))
    continue
  fi

  # 2. Eliminar asignación anterior y crear nueva asignación en la reserva destino
  ROW_ERR=0
  if [[ -n "$ass_id" && -n "$assignee" && -n "$job_type" ]]; then
    DEST="${dst_admin}:${loc}.${target_res}"
    SRC="${src_admin}:${loc}.${flat_res}.${ass_id}"
    ASS_TYPE=$(echo "$assignee" | cut -d'/' -f1 | sed 's/s$//' | tr '[:lower:]' '[:upper:]')
    ASS_VAL=$(echo "$assignee" | cut -d'/' -f2)

    if [[ "$DRY_RUN" == "true" ]]; then
      echo "[DRY-RUN] bq rm --reservation_assignment --force --project_id=${src_admin} --location=${loc} ${SRC}"
      echo "[DRY-RUN] bq mk --reservation_assignment --project_id=${dst_admin} --location=${loc} --reservation_id=${DEST} --assignee_type=${ASS_TYPE} --assignee_id=${ASS_VAL} --job_type=${job_type}"
    elif ! (bq rm --reservation_assignment --force --project_id="$src_admin" --location="$loc" "$SRC" >/dev/null 2>&1 && \
            bq mk --reservation_assignment --project_id="$dst_admin" --location="$loc" --reservation_id="$DEST" \
              --assignee_type="$ASS_TYPE" --assignee_id="$ASS_VAL" --job_type="$job_type" >/dev/null 2>&1); then
      ROW_ERR=1
    fi
  fi

  if [[ "$ROW_ERR" -gt 0 ]]; then
    echo "$SRC_KEY" >> "$SRC_ERR_FILE"
    STATUS="FAILED"
    FAILED=$((FAILED + 1))
  elif [[ "$DRY_RUN" == "true" ]]; then
    STATUS="DRY_RUN"
  else
    STATUS="MIGRATED"
  fi
  echo "${TS},${src_admin},${dst_admin},${loc},${flat_res},${target_res},${edition},${ass_id},${STATUS}" >> "$EDITIONS_RESULTS_CSV"
done < <(awk 'NR>1 {print}' "$EDITIONS_CSV")

# 3. Eliminar cada reserva antigua en source_admin_project tras migrar todas sus filas sin error
while IFS='|' read -r src_admin loc flat_res; do
  [[ -z "$src_admin" ]] && continue
  SRC_KEY="${src_admin}|${loc}|${flat_res}"
  if grep -qxF "$SRC_KEY" "$SRC_ERR_FILE"; then
    echo "[WARN] Se omite eliminar ${src_admin}:${loc}.${flat_res} por errores en la migración de sus asignaciones." >&2
    continue
  fi

  if [[ "$DRY_RUN" == "true" ]]; then
    echo "[DRY-RUN] bq rm --reservation --force --project_id=${src_admin} --location=${loc} ${flat_res}"
  else
    REM_ASS=$(bq ls --reservation_assignment --project_id="$src_admin" --location="$loc" --format=json "${src_admin}:${loc}.${flat_res}" 2>/dev/null || true)
    REM_CNT=0
    [[ "$REM_ASS" == \[* ]] && REM_CNT=$(echo "$REM_ASS" | jq 'length')
    if [[ "$REM_CNT" -eq 0 ]]; then
      bq rm --reservation --force --project_id="$src_admin" --location="$loc" "$flat_res" >/dev/null 2>&1 || true
    else
      echo "[WARN] La reserva ${src_admin}:${loc}.${flat_res} aún tiene ${REM_CNT} asignaciones; no se elimina." >&2
    fi
  fi
done < "$SRC_RES_LIST"

echo "[INFO] Filas procesadas: ${COUNT} -> ${EDITIONS_RESULTS_CSV}"
[[ "$FAILED" -gt 0 ]] && exit 1 || exit 0
