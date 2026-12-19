# ADR-0008 — Workflows reutilizables

**Estado:** aceptada.

## Contexto

Con la action, cada proyecto escribía su workflow:
- los mismos jobs (test, package, publish, release);
- la imagen elegida a mano;
- el destino de publicación repetido en cada repositorio.

Los repositorios con varios proyectos, como los de librerías generadas, acababan con workflows de cientos de líneas, con su matriz, sus condiciones y su propio despliegue, y reimplementaban con contenedores propios lo que ya hacen las imágenes runner.

La regla «no hay workflows reutilizables impuestos» dejaba esa composición a cada proyecto.

## Decisión

- **Workflows reutilizables** (`workflow_call`) como capa opcional sobre la action. La action sigue disponible para quien componga sus propios jobs.
  - [`project.yml`](../../.github/workflows/project.yml): un proyecto de cualquier tecnología. Hace `test` y `package`; `publish` en la rama por defecto y en los tags; y `deploy` opcional en su environment.
  - [`projects.yml`](../../.github/workflows/projects.yml): repositorios con varios proyectos, sean librerías generadas o un monorepo. Un comando del proyecto (`prepare`) deja el manifiesto `.cicd/projects.json`, y cada proyecto pasa por `project.yml` en paralelo. En las pull requests, además, el comentario y las aprobaciones requeridas.
  - [`release.yml`](../../.github/workflows/release.yml): release manual con el token de la GitHub App. cicd se publica con él.
- **La imagen sale del proyecto:** con `image: auto`, la action lee el `.tool-versions` (formato de asdf y mise):
  - `java 25` → `java:25`;
  - `nodejs 26` → `node:26`;
  - sin `.tool-versions` → `base`, si el proyecto no tiene un descriptor conocido; si lo tiene, falla y pide añadirlo.
- **El destino de publicación es configuración, no código:** `cicd publish` sin destino lee `CICD_PUBLISH_<ECOSISTEMA>`, una variable de la organización que cada repositorio puede sobrescribir.
- **El manifiesto es genérico:** lleva nombre, directorio y, opcionalmente, versión, imagen, variables y si se publica. cicd no sabe quién lo escribe. Los despliegues no van en el manifiesto: los decide el workflow del proyecto (entrada `deploy`).
- **Versión:**
  - Los workflows usan la action `eagerminds/ci-cd/actions/cicd@v1`.
  - Le pasan `toolkit-ref: ${{ job.workflow_ref }}`. Así el toolkit y las imágenes son los de la versión con la que se llama al workflow: `@v1`, `@v1.4.2` o `@v1.4.3-dev.57`.
  - No se hace checkout de cicd: la action llega con `uses:` y el toolkit, en las imágenes de esa versión.

## Consecuencias

- **Workflows mínimos:** un proyecto típico se queda en unas diez líneas de workflow. Cambiar de imagen o de destino de publicación es configuración, no un cambio en cada repositorio.
- **La action de los workflows es la de la última release del major (`v1`)**, no la de la versión del workflow.
  - Sus cambios deben ser compatibles dentro del major.
  - Una entrada nueva de la action solo la pueden usar los workflows cuando sale la release que la trae: las versiones de desarrollo de los workflows usan la action de la última release.
- **Requisitos de `job.workflow_ref`:** necesita el runner 2.334.0 o posterior y no existe en GitHub Enterprise Server. Sin él, las imágenes son las de la action.
- **Secretos:** cada workflow declara como opcionales los que usa (`NPM_TOKEN`, `SONAR_TOKEN`, `RELEASE_APP_*` y `CICD_APPROVALS_TOKEN`). Desde la organización de cicd los reciben con `secrets: inherit`; desde otra, que no admite `inherit`, se pasan por nombre ([configuración](../configuracion.md#workflows-reutilizables)).
