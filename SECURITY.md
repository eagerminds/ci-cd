# Seguridad

Todos los proyectos que usan cicd ejecutan su código y sus imágenes, así que un fallo de seguridad
aquí afecta a todos ellos. Gracias por avisar.

## Versiones con soporte

Solo la última release de la versión mayor actual (`v1`) recibe correcciones de seguridad. Las
releases anteriores no se corrigen: actualiza a la última `v1.x.y`.

## Cómo informar de una vulnerabilidad

**No abras un issue público ni una pull request.** Usa el aviso privado de GitHub:
[**Security → Report a vulnerability**](https://github.com/eagerminds/ci-cd/security/advisories/new).

Incluye, si puedes:

- qué componente afecta (action, workflow reutilizable, toolkit, imagen o chart) y en qué versión;
- cómo reproducirlo y su impacto;
- una propuesta de corrección, si la tienes.

Confirmaremos la recepción en un plazo de 5 días laborables y te mantendremos informado hasta la
corrección, que se publicará como release con su aviso de seguridad (GitHub Security Advisory).

## Fuera de alcance

- Vulnerabilidades de las herramientas de terceros de las imágenes (JDK, Node, Python, AWS CLI…):
  infórmalas a su proyecto; nosotros publicamos imágenes nuevas cuando sale la corrección.
- La configuración de cada proyecto que usa cicd (roles de AWS, secretos, permisos de sus
  workflows): ver [docs/seguridad.md](docs/seguridad.md).
