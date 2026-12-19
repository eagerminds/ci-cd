# ADR-0004 — GitHub primero; proveedores como adaptadores

**Estado:** aceptada

## Contexto

La compañía trabaja en GitHub y quiere centrarse en él. Aun así, otros proveedores pueden ser
necesarios más adelante, y las operaciones (build, publicación, despliegue, release) no dependen
del proveedor: solo necesitan saber el repositorio, la ref, el commit, la PR, el número de build,
quién lanzó la ejecución, un token OIDC y dónde dejar un resumen.

## Decisión

- **GitHub Actions es el único proveedor soportado** en la versión 1.
- Todo lo específico de un proveedor está en un **adaptador** `toolkit/lib/providers/<p>.sh`
  (`detect`, `context`, `oidc_token`, `oidc_hint`, `summary`) que rellena las variables `CTX_*`;
  las operaciones solo leen `CTX_*`.
- El adaptador `local` (git, sin OIDC) permite ejecutar el toolkit fuera de CI con la misma imagen.
- La integración con el proveedor (la action de GitHub) vive fuera del toolkit.

## Consecuencias

- Añadir un proveedor es un adaptador, su integración (equivalente a la action) y tests; ninguna
  operación cambia.
- Los destinos propios del ecosistema de GitHub (GitHub Packages, GHCR) son destinos de
  publicación como cualquier otro y funcionan desde cualquier proveedor con un token adecuado.
