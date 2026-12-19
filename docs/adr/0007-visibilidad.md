# ADR-0007 — Visibilidad de cicd y de los proyectos

**Estado:** aceptada

## Contexto

GitHub ofrece las mismas funcionalidades de Actions en repositorios públicos y privados. Lo que
cambia es el coste de los runners alojados por GitHub:

- **Públicos**: los runners estándar (Linux, Windows y macOS) son gratuitos y sin límite de minutos.
- **Privados**: cada cuenta u organización tiene un saldo mensual incluido según su plan (12 USD en
  Free, 18 USD en Pro y Team, 300 USD en Enterprise Cloud), compartido por todos sus repositorios
  privados. El minuto de Linux (2 núcleos) cuesta 0,006 USD y el de macOS 0,062 USD, unas 10 veces
  más. Sin método de pago, al agotar el saldo los workflows se bloquean; con él, se cobra el exceso
  hasta los presupuestos configurados.
- **Runners autohospedados**: no gastan el saldo.

Fuente: [How use of GitHub Actions is measured](https://docs.github.com/en/billing/concepts/product-billing/github-actions).

Además, GitHub solo permite usar una action de un repositorio privado desde **otros repositorios
privados del mismo propietario** ([Sharing actions and workflows from your private repository](https://docs.github.com/en/actions/how-tos/reuse-automations/share-across-private-repositories)),
y un paquete privado de GHCR exige dar acceso de lectura a cada repositorio que lo usa
([Manage Actions access](https://docs.github.com/en/packages/learn-github-packages/configuring-a-packages-access-control-and-visibility#ensuring-workflow-access-to-your-package)).

## Decisión

- `eagerminds/ci-cd` (toolkit, action y workflows reutilizables) y las imágenes `cicd-*` de GHCR
  son **públicos**, con licencia [Apache 2.0](../../LICENSE).
- Cualquier repositorio, público o privado, de `eagerminds` o de otra cuenta, usa la action, los
  workflows y las imágenes sin configurar accesos, y los workflows del propio cicd (los tests de
  cada PR y, sobre todo, `images.yml`, la construcción multiarquitectura de toda la matriz) no
  gastan saldo.
- La visibilidad de cada proyecto es independiente de la de cicd: un proyecto privado sigue
  siéndolo. El código no supone ninguna: la action descarga las imágenes sin credenciales y, solo
  si GHCR lo rechaza (una imagen privada, como la de una copia de cicd en otra cuenta), con el
  `GITHUB_TOKEN` del job.

## Consecuencias

- Los proyectos no necesitan `packages: read` ni accesos por paquete para las imágenes, y en local
  se descargan sin `docker login`.
- GHCR crea cada paquete nuevo como privado: tras la primera publicación de una imagen hay que
  hacerla pública, y es **irreversible**
  ([visibilidad](../actualizacion.md#visibilidad-del-repositorio-y-de-las-imágenes)).
- Todo cicd es público: el código, las imágenes y los logs y artefactos de sus workflows. No deben
  contener nada interno; los valores de cada organización (cuentas, roles, dominios) van en las
  variables y los secretos de los proyectos.
- Todos los proyectos ejecutan lo que apunta `v1`: cicd aplica a sí mismo las medidas de
  [seguridad para repositorios públicos](../seguridad.md#github), y quien puede empujar a `main` o
  mover los tags `v*` debe estar limitado.
- Los proyectos privados sí gastan su saldo. Las apps Swift ([ADR-0005](0005-modo-nativo.md)) son
  las que más: un job macOS consume la cuota unas 10 veces más rápido que uno Linux, así que los
  jobs macOS hacen solo lo que exige macOS.
- Los runners autohospedados, solo en repositorios privados (en uno público, una PR de un fork
  podría ejecutar código en la máquina).
