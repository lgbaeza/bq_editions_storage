# Migración Organizacional de BigQuery: Flat-Rate a Editions y Almacenamiento Físico

**Alcance:** Migración a escala organizacional desde reservas heredadas **Flat-Rate** y almacenamiento **Lógico (`LOGICAL`)** hacia **BigQuery Editions** y almacenamiento **Físico (`PHYSICAL`)**.

> **Principio de Secuenciación:** BigQuery impide cambiar el modelo de almacenamiento de un dataset a `PHYSICAL` mientras su proyecto propietario siga asignado a una reserva de slots *Flat-Rate* heredada. Por ello, la migración y verificación de reservas a **Editions (`02` → `03`)** debe completarse siempre antes de migrar datasets a **Almacenamiento Físico (`04` → `05`)**.

---

## 1. Arquitectura y Flujo con Validaciones Manuales

Todos los scripts son autocontenidos y no requieren parámetros por línea de comandos: leen la configuración global desde `params.sh` y operan sobre archivos CSV intermedios que actúan como **compuertas de validación manual** antes de aplicar cualquier cambio en producción.

```mermaid
flowchart LR
    P["params.sh\nConfig. inicial"] --> S0["00_setup.sh\nDescubrimiento Org."]
    S0 -->|"projects.csv\nregions.csv"| M1{{"Validación Manual\nprojects.csv / regions.csv"}}

    M1 --> A0["01_a_list_flatrate_commitments.sh\nCommitments Flat-Rate"]
    A0 -->|"flatrate_commitments.csv"| R0(["Revisión\nflatrate_commitments.csv"])
    M1 --> A1["01_b_list_reservations.sh\nInventario Reservas"]
    A1 -->|"editions.csv"| M2{{"Validación Manual\neditions.csv"}}
    M2 --> E2["02_migrate_editions.sh\nMigrar a Editions"]
    E2 --> V3["03_verify_editions.sh\nVerificar Editions"]

    M1 --> A2["01_c_analyze_storage_strategy.sh\nAnálisis Storage"]
    A2 -->|"storage_strategy.csv"| M3{{"Validación Manual\nstorage_strategy.csv"}}

    V3 -->|"Desbloquea\nPHYSICAL"| S4["04_migrate_storage.sh\nMigrar a PHYSICAL"]
    M3 --> S4
    S4 --> V5["05_verify_storage.sh\nVerificar Storage"]
```

---

## 2. Configuración Inicial y Puntos de Control Manual

1. **Configurar `params.sh`:**
   * Definir `ORG_NAME` con el dominio textual de la organización.
   * Ajustar valores sugeridos por defecto: `TARGET_EDITION` (`ENTERPRISE`), `DISCOUNT_MULTIPLIER` (multiplicador contractual sobre precio lista, ej. `0.85`), `MIN_MONTHLY_SAVINGS` y `DRY_RUN` (`"true"` para simular sin mutar recursos).
2. **Validación Manual 1 — `projects.csv` y `regions.csv` (tras `00_setup`):**
   * Verificar la lista de proyectos y regiones con uso activo en la organización. Permite acotar la ejecución por oleadas (dejando solo ciertas regiones o proyectos) o agregar algún proyecto administrador destino adicional.
   * Opcionalmente, revisar `flatrate_commitments.csv` (generado por `01_a_list_flatrate_commitments`) para inventariar los *capacity commitments* Flat-Rate vigentes, su plan y fecha de término.
3. **Validación Manual 2 — `editions.csv` (tras `01_b_list_reservations`):**
   * `editions.csv` lista una fila por cada asignación (`assignment_id`, `assignee`, `job_type`), o una fila sin asignación si la reserva está vacía. Esto permite **separar una reserva con muchas asignaciones** en múltiples reservas destino simplemente ajustando `target_reservation` (y `target_admin_project`, `target_edition`, `baseline_slots`, `autoscale_max_slots`, múltiplos de 50) por fila antes de migrar.
4. **Validación Manual 3 — `storage_strategy.csv` (tras `01_c_analyze_storage_strategy`):**
   * Revisar los ratios de compresión, el costo de *Time Travel* / *Fail-Safe* y el beneficio neto mensual estimado, ajustando `recommend_migrate` (`true`/`false`) antes de aplicar el cambio (considerando la ventana de bloqueo de 14 días de BigQuery tras cambiar el modelo de facturación de un dataset).

---

## 3. Ejecución Paso a Paso y Comando Clave por Etapa

Todos los scripts se ejecutan desde la raíz del repositorio con `bash scripts/<nombre>.sh` (también admiten `./scripts/<nombre>.sh` o `sh scripts/<nombre>.sh`).

### `00_setup` — Descubrimiento Organizacional (`00_setup.sh`)
Traduce el nombre textual de la organización (`ORG_NAME`) a su `ORG_ID` numérico e identifica todos los proyectos y regiones con datasets o reservas activas, generando `projects.csv` y `regions.csv`.

* **Cómo ejecutar:**
  ```bash
  bash scripts/00_setup.sh
  ```
  *(Revisar manualmente `projects.csv` y `regions.csv` antes de avanzar).*
* **Comando clave interno:**
  ```bash
  gcloud organizations list --filter="displayName=${ORG_NAME}" --format="value(ID)"
  gcloud asset search-all-resources --scope="organizations/${ORG_ID}" --asset-types="bigquery.googleapis.com/Dataset,bigqueryreservation.googleapis.com/Reservation"
  ```

### `01_analyze` — Diagnóstico de Commitments, Reservas y Almacenamiento
* **`01_a_list_flatrate_commitments.sh`:** Recorre `projects.csv` y `regions.csv` listando todos los *capacity commitments* e indicando cuáles son *Flat-Rate* en la columna `is_flat_rate` (junto a su `edition`, `plan` y `state`) en `flatrate_commitments.csv`.
  * **Cómo ejecutar:**
    ```bash
    bash scripts/01_a_list_flatrate_commitments.sh
    ```
  * **Comando clave interno:**
    ```bash
    bq ls --capacity_commitment --project_id="${PROJECT_ID}" --location="${REGION}" --format=json
    ```

* **`01_b_list_reservations.sh`:** Recorre `projects.csv` y `regions.csv` listando todas las reservas (*Flat-Rate* y *Editions*) y sus asignaciones en `editions.csv`.
  * **Cómo ejecutar:**
    ```bash
    bash scripts/01_b_list_reservations.sh
    ```
    *(Validar manualmente `editions.csv` antes de ejecutar el paso `02`).*
  * **Comando clave interno:**
    ```bash
    bq ls --reservation --project_id="${PROJECT_ID}" --location="${REGION}" --format=json
    ```

* **`01_c_analyze_storage_strategy.sh`:** Calcula en cada proyecto y región el peso lógico vs. físico (incluyendo *Time Travel* y *Fail-Safe*) y la eficiencia mensual proyectada en `storage_strategy.csv`.
  * **Cómo ejecutar:**
    ```bash
    bash scripts/01_c_analyze_storage_strategy.sh
    ```
    *(Validar manualmente la columna `recommend_migrate` en `storage_strategy.csv` antes de ejecutar el paso `04`).*
  * **Comando clave interno:**
    ```sql
    SELECT project_id, table_schema, SUM(active_logical_bytes), SUM(active_physical_bytes + fail_safe_physical_bytes)
    FROM `${PROJECT_ID}`.`region-${REGION}`.INFORMATION_SCHEMA.TABLE_STORAGE
    WHERE deleted = FALSE GROUP BY 1, 2
    ```

### `02_migrate_editions` — Migración de Reservas (`02_migrate_editions.sh`)
Crea cada reserva de BigQuery Editions en el `target_admin_project` validado en `editions.csv`, elimina las asignaciones anteriores, crea las nuevas asignaciones (`PROJECT`, `FOLDER` u `ORGANIZATION`) en la reserva destino y finalmente elimina la reserva antigua.

* **Cómo ejecutar:**
  ```bash
  # Previsualización sin aplicar cambios (opcional)
  bash scripts/02_migrate_editions.sh --dry-run

  # Ejecución efectiva
  bash scripts/02_migrate_editions.sh
  ```
* **Comando clave interno:**
  ```bash
  bq mk --reservation --project_id="${TARGET_ADMIN_PROJECT}" --edition="${TARGET_EDITION}" --slots="${BASELINE_SLOTS}" --autoscale_max_slots="${AUTOSCALE_MAX_SLOTS}" "${TARGET_RESERVATION}"
  bq rm --reservation_assignment --force --project_id="${SOURCE_ADMIN_PROJECT}" --location="${LOCATION}" "${SOURCE_ADMIN_PROJECT}:${LOCATION}.${FLAT_RATE_RESERVATION}.${ASSIGNMENT_ID}"
  bq mk --reservation_assignment --project_id="${TARGET_ADMIN_PROJECT}" --location="${LOCATION}" --reservation_id="${TARGET_ADMIN_PROJECT}:${LOCATION}.${TARGET_RESERVATION}" --assignee_type="${ASS_TYPE}" --assignee_id="${ASS_VAL}" --job_type="${JOB_TYPE}"
  bq rm --reservation --force --project_id="${SOURCE_ADMIN_PROJECT}" --location="${LOCATION}" "${FLAT_RATE_RESERVATION}"
  ```

### `03_verify_editions` — Verificación de Editions (`03_verify_editions.sh`)
Audita que cada reserva destino exista en su `target_admin_project` con la edición y *slots* esperados, y certifica en `projects.csv` y `regions.csv` que ninguna reserva *Flat-Rate* conserve asignaciones activas.

* **Cómo ejecutar:**
  ```bash
  bash scripts/03_verify_editions.sh
  ```
* **Comando clave interno:**
  ```bash
  bq show --reservation --project_id="${TARGET_ADMIN_PROJECT}" --location="${LOCATION}" --format=json "${TARGET_RESERVATION}"
  ```

### `04_migrate_storage` — Migración a Almacenamiento Físico (`04_migrate_storage.sh`)
Actualiza a facturación `PHYSICAL` todos los datasets aprobados (`recommend_migrate = true`) en `storage_strategy.csv` mediante actualización directa de metadatos del dataset.

* **Cómo ejecutar:**
  ```bash
  # Previsualización sin aplicar cambios (opcional)
  bash scripts/04_migrate_storage.sh --dry-run

  # Ejecución efectiva (correr únicamente tras superar 03_verify_editions)
  bash scripts/04_migrate_storage.sh
  ```
* **Comando clave interno:**
  ```bash
  bq update --dataset --storage_billing_model=PHYSICAL "${PROJECT_ID}:${DATASET_ID}"
  ```

### `05_verify_storage` — Verificación de Almacenamiento (`05_verify_storage.sh`)
Comprueba sobre cada dataset elegible que la propiedad `storageBillingModel` reporte efectivamente `PHYSICAL`, emitiendo el reporte de auditoría `storage_verification.csv`.

* **Cómo ejecutar:**
  ```bash
  bash scripts/05_verify_storage.sh
  ```
* **Comando clave interno:**
  ```bash
  bq show --format=json "${PROJECT_ID}:${DATASET_ID}" | jq -r '.storageBillingModel // "LOGICAL"'
  ```

---

## 4. Permisos IAM Requeridos a Nivel Organización

* **`roles/resourcemanager.organizationViewer`** y **`roles/resourcemanager.folderViewer`** *(más `roles/cloudasset.viewer` opcional)* — Resolución de organización, jerarquía de carpetas e inventario en `00_setup`.
* **`roles/bigquery.resourceAdmin`** — Lectura de commitments y reservas, creación en proyectos administradores destino y reasignación de cargas en `01_a`, `01_b`, `02` y `03`.
* **`roles/bigquery.dataOwner`** *(o rol personalizado con `bigquery.datasets.get`, `bigquery.datasets.update` y `bigquery.tables.list`)* — Análisis de `TABLE_STORAGE` y actualización de `storage_billing_model` en `01_c`, `04` y `05`.
