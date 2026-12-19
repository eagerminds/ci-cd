# ADR-0001 — Una action que ejecuta el toolkit en imágenes runner

**Estado:** aceptada

## Contexto

GitHub Actions ofrece varios mecanismos de reutilización entre repositorios:

1. **Workflows reutilizables** (`uses: org/repo/.github/workflows/x.yml@v1` a nivel de job):
   reutilizan jobs completos.
2. **Jobs en contenedor** (`container: imagen`): todos los pasos del job corren en esa imagen.
3. **Docker actions** (`runs: using: docker`): una imagen fija por action, construida o
   descargada en cada uso.
4. **Composite actions**: pasos reutilizables que se ejecutan en el runner.

Requisitos clave: multi-tecnología y multi-versión sin duplicar código, operaciones componibles
(no workflows rígidos), versionadas, y que ni los runners ni las máquinas de los desarrolladores
dependan de bash, toolchains o sistema operativo: solo de Docker.

## Decisión

El toolkit `cicd` se distribuye **dentro de imágenes runner versionadas** en GHCR (una por
tecnología/versión de toolchain, más una `base`), y los proyectos lo invocan con una **composite
action** (`eagerminds/ci-cd/actions/cicd@v1`) que ejecuta `docker run` de la imagen indicada con
el contexto del workflow. En local, la misma imagen con `docker run`.

## Motivos

- **Workflows reutilizables**: imponen el workflow completo, lo que contradice que cada proyecto
  decida qué, cuándo y en qué orden; además limitan el anidamiento y la composición con pasos
  propios.
- **`container:`**: fija una sola imagen por job (no se puede compilar con `java:25` y publicar la
  imagen Docker con `base` en el mismo job), la versión del toolkit queda en cada workflow en vez
  de seguir a la action, y el acceso a Docker y a las cachés hay que configurarlo en cada proyecto.
- **Docker actions**: una imagen por action; elegir toolchain obligaría a una action por
  tecnología × versión, o a construir la imagen en cada ejecución.
- **Composite action + imágenes runner**: el toolchain y el toolkit viajan juntos; una línea de
  `matrix.txt` añade una versión; la referencia de la action fija la versión del toolkit
  (versionado y control de cambios); cada paso elige su imagen; la action concentra lo específico
  de GitHub (OIDC, `GITHUB_*`, cachés, socket de Docker), y el mismo comando funciona en local.

## Consecuencias

- Los proyectos solo referencian la action; las imágenes están en GHCR, son públicas ([ADR-0007](0007-visibilidad.md); la action también descarga imágenes privadas, con el token del job) y multi-arquitectura (amd64 y arm64).
- La action necesita Docker en el runner (los runners Linux alojados por GitHub lo traen; en
  macOS o Windows no hay Docker por defecto).
- Proyectos con toolchains no cubiertos piden una línea nueva en la matriz.
- Las imágenes se reconstruyen en cada release del toolkit (parches de seguridad del SO incluidos).
