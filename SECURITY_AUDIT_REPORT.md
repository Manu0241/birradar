# Informe de auditoría de seguridad: Birradar

**Fecha:** 14 de diciembre de 2026
**Alcance:** repositorio `birradar` (Next.js 16 + Supabase, desplegado en Vercel) y pruebas no destructivas contra su proyecto de Supabase y `www.birradar.es`.
**Método:** revisión manual del código (SAST), `npm audit` (SCA), pruebas dinámicas contra un servidor de producción local (`next start`) y sondas de solo lectura contra la API de Supabase con la clave pública `anon`.

---

## 1. Resumen ejecutivo

Birradar es una app web en la que casi toda la lógica de negocio y de permisos vive en Supabase (Row Level Security y funciones `SECURITY DEFINER`). El navegador habla directamente con Supabase usando la clave pública `anon`, y Next.js solo sirve páginas y una ruta de cron.

Resultado general: **la base es razonablemente sólida.** Las funciones de administración rechazan a quien no es administrador, el esquema de la API no se puede listar y no hay secretos en el código ni en el historial de git. Aun así se encontraron y **corrigieron** estos problemas:

- **Crítico:** Next.js 16.2.6 tenía vulnerabilidades conocidas graves, entre ellas ejecución remota de código en `next/og` (que la app usa para las imágenes para compartir). Se ha actualizado a 16.5.1 y `npm audit` da 0 vulnerabilidades.
- **Alto:** XSS almacenado. El nombre de un bar, que escribe cualquier persona registrada, se metía sin escapar en un `<script type="application/ld+json">` de las páginas públicas `/bar/[slug]`.
- **Medio:** no había cabeceras de seguridad (ni CSP, ni protección contra clickjacking, etc.), las fotos de perfil aceptaban cualquier URL (rastreo de IP de quien las ve) y el registro revelaba qué correos tienen cuenta.
- **Bajo:** el endpoint del cron devolvía recuentos y mensajes de error internos a cualquiera, y la comparación del secreto no era de tiempo constante.

**Actualización (mismo día):** con acceso de administrador a Supabase (conector oficial, con autorización del propietario) se auditó la base de datos por dentro. Aparecieron dos problemas más, que se corrigieron junto con todo el endurecimiento previsto (sección 3b):

- **Alto:** se podían conseguir puntos ilimitados enviando una `fecha` falsa en los precios.
- **Medio:** la tabla `usuarios` no tenía RLS y cualquier visitante sin sesión podía escribir en ella.

Lo único que queda pendiente son ajustes de paneles externos (Vercel, Supabase Auth, ntfy).

## 2. Inventario del proyecto

| Elemento | Detalle |
|---|---|
| Framework | Next.js 16.5.1 (App Router, Turbopack), React 19.2.4, TypeScript |
| Backend | Supabase (Postgres + Auth + PostgREST), cliente `@supabase/supabase-js` en el navegador |
| Autenticación | Supabase Auth: Google OAuth, y correo con contraseña y código OTP |
| Autorización | RLS en Postgres + `es_admin()` / tabla `admins` + funciones `admin_*` |
| Rutas de servidor | `/api/keepalive` (cron de Vercel), páginas ISR `/bar/[slug]`, `/canas-baratas`, `/cartel/[slug]`, imágenes OG, `sitemap`, `robots` |
| Panel de administración | `/admin` (página de cliente; el control real lo hace la base de datos) |
| Secretos | `.env.local` (no versionado): URL de Supabase, clave `anon` (pública por diseño) y token público de Mapbox. No hay `service_role` en el proyecto |
| Terceros | Mapbox / OpenStreetMap (teselas), Google Fonts (solo en el servidor, URL fija), fotos de Google |

**Puntos de entrada de datos:** formularios de alta de precio y bar, notas, registro e inicio de sesión, metadatos de la cuenta (`full_name`, `avatar_url`), parámetro `?bar=` y `[slug]` en la URL, y la cabecera `Authorization` del cron.

## 3. Hallazgos y correcciones

### V-01: Dependencias con vulnerabilidades críticas (Next.js 16.2.6 y transitivas)
- **Gravedad:** CRÍTICO
- **Ubicación:** `package.json`, `package-lock.json`
- **Riesgo:** `npm audit` informaba de 18 vulnerabilidades (2 críticas y 8 altas). En `next` había, entre otras, RCE en `next/og ImageResponse` (GHSA-vcvr-r3jv-pc5j), que la app usa en `app/opengraph-image.tsx` y `app/bar/[slug]/opengraph-image.tsx`; RCE y SSRF en la optimización de imágenes; envenenamiento de la caché ISR; y DoS en Server Actions. También `cross-spawn` (crítica, inyección de comandos en Windows, solo en herramientas de desarrollo), `postcss`, `sharp`, `brace-expansion`, `js-yaml`, `nanoid` y otras.
- **Corrección:** `next` y `eslint-config-next` pasan a **16.5.1** (misma versión mayor, fijada exacta) y se ejecutó `npm audit fix` para las dependencias transitivas. Copia del `package.json` y `package-lock.json` anteriores en la carpeta temporal de la sesión; también están en git.
- **Verificación:** `npm audit` → **found 0 vulnerabilities**. `npm run build` compila sin errores.

### V-02: XSS almacenado en el JSON-LD de las páginas de bar
- **Gravedad:** ALTO
- **Ubicación:** `app/bar/[slug]/page.tsx:56` (y el mismo patrón en `app/canas-baratas/page.tsx:46`)
- **Riesgo:** `dangerouslySetInnerHTML={{ __html: JSON.stringify(jsonLd) }}`. `JSON.stringify` no escapa `<`. Cualquier persona registrada puede crear un bar con el nombre `</script><script>…</script>`. Ese nombre acaba en la página pública e indexable del bar y ejecuta JavaScript a quien la visite: podría robar la sesión de Supabase guardada en `localStorage`, también la de un administrador.
- **Corrección:** nueva función `jsonParaScript()` en `lib/seguridad.ts`, que escapa `<`, `>`, `&`, U+2028 y U+2029 como secuencias `\uXXXX` (el JSON sigue siendo válido). Se usa en las dos páginas.
- **Verificación:** prueba con `{"name":"</script><script>alert(document.cookie)</script>"}`: la salida no contiene `<` ni `>` y `JSON.parse` devuelve el objeto original. Comprobado en el HTML de `/bar/uax-…` servido por `next start`.

### V-03: Sin cabeceras de seguridad HTTP (CSP, clickjacking, nosniff…)
- **Gravedad:** MEDIO
- **Ubicación:** `next.config.ts` (estaba vacío). En producción solo había `Strict-Transport-Security` (la pone Vercel).
- **Riesgo:** la web, incluido `/admin`, se podía cargar dentro de un iframe (clickjacking sobre "Borrar cuenta" o "Bloquear"). Sin CSP, cualquier inyección podía cargar recursos o mandar datos a cualquier dominio. Además se anunciaba `X-Powered-By: Next.js`.
- **Corrección:** en `next.config.ts`:
  - `Content-Security-Policy`: `default-src 'self'`; imágenes solo de `self`, `data:`, `blob:`, `*.googleusercontent.com`, Mapbox y OSM; `connect-src` solo a la propia web y a Supabase; `frame-ancestors 'none'`, `object-src 'none'`, `base-uri 'self'`, `form-action 'self'`, `upgrade-insecure-requests`.
  - `X-Frame-Options: DENY`, `X-Content-Type-Options: nosniff`, `Referrer-Policy: strict-origin-when-cross-origin`, `Permissions-Policy` (geolocalización solo en la propia web; cámara, micrófono y pagos desactivados), `Strict-Transport-Security: max-age=63072000; includeSubDomains`, `Cross-Origin-Opener-Policy: same-origin-allow-popups`.
  - `poweredByHeader: false`; `Cache-Control: no-store` en `/admin` y `/api/*`.
  - Copia del `next.config.ts` original en la carpeta temporal de la sesión; también está en git.
- **Limitación conocida:** `script-src` incluye `'unsafe-inline'`, porque Next.js mete scripts en línea y las páginas son estáticas/ISR. Una CSP con *nonce* obligaría a renderizar todas las páginas en cada visita (más coste y peor rendimiento). Por eso la protección principal frente a XSS es el escapado de V-02 y el escapado automático de React; la CSP es una segunda barrera (sobre todo frente a la fuga de datos y el clickjacking).
- **Verificación:** `curl -I` contra `next start` muestra todas las cabeceras y ninguna `X-Powered-By`. En el navegador, `/`, `/bar/…`, `/canas-baratas`, `/cartel/…` y `/admin` cargan sin ninguna violación de CSP en consola; el mapa (16 teselas de Mapbox) y los datos de Supabase cargan correctamente.

### V-04: Fotos de perfil con URL arbitraria (rastreo / contenido no moderado)
- **Gravedad:** MEDIO
- **Ubicación:** `app/page.tsx` (`cargarPerfil`) y renderizado en `Perfil.tsx`, `NotasBar.tsx`, `FichaBar.tsx` y `admin/page.tsx`
- **Riesgo:** el perfil se crea con `meta.avatar_url`, y en las cuentas de correo los metadatos los controla la propia persona (`auth.updateUser({ data: { avatar_url } })`). Así se podía poner como foto una URL propia que se carga en el navegador de todo el que vea el ranking, las notas o la corona del bar: eso filtra su IP y su hora de visita, y permite cambiar la imagen después de pasar moderación.
- **Corrección:** `avatarSeguro()` en `lib/seguridad.ts` solo acepta `https://*.googleusercontent.com`. Se aplica al guardar el perfil y en todos los `<img>` de avatar. La CSP (`img-src`) lo refuerza en el navegador y `supabase/seguridad.sql` añade un `CHECK` en la base de datos.
- **Verificación:** pruebas unitarias. Una URL de Google se acepta; se rechazan `javascript:alert(1)`, `https://evil.com/p.png`, `https://googleusercontent.com.evil.com/x`, `http://lh3.googleusercontent.com/a`, `""` y `null`. Los 19 avatares actuales en la base de datos son de `lh3.googleusercontent.com`, así que no cambia nada para la gente.

### V-05: Enumeración de cuentas en el registro
- **Gravedad:** MEDIO (BAJO en la práctica)
- **Ubicación:** `app/components/Acceso.tsx` (`registrar`, `mensajeError`)
- **Riesgo:** al registrarse con un correo ya existente, la app decía "Ya hay una cuenta con este correo". Con eso cualquiera podía comprobar si una persona concreta usa Birradar.
- **Corrección:** el registro muestra siempre la misma pantalla de código, con un texto neutro ("Si los datos son correctos, te llegará un correo… Si ya tenías cuenta con este correo no te llegará código: vuelve y entra, o recupera tu contraseña"). El mensaje de error equivalente también es neutro. No se quita ninguna función: quien ya tiene cuenta sigue sabiendo qué hacer.
- **Verificación:** revisión del código y compilación. No se probó creando cuentas reales en producción (crear cuentas está fuera de lo autorizado).

### V-06: El endpoint del cron filtraba información interna y comparaba el secreto en tiempo no constante
- **Gravedad:** BAJO
- **Ubicación:** `app/api/keepalive/route.ts`
- **Riesgo:** en producción `GET /api/keepalive` respondía **200 sin autenticación** con el número de bares, precios y usuarios, y en caso de error devolvía `error.message` de Postgres. Eso indica que `CRON_SECRET` **no está configurado en Vercel**. La comparación `!==` del secreto podía, en teoría, filtrarlo midiendo tiempos.
- **Corrección:** la respuesta pública es solo `{ ok, fecha }`, los errores van a los logs del servidor y el secreto se compara con `crypto.timingSafeEqual`. Se mantiene el comportamiento actual de "si no hay secreto, la ruta funciona", para no romper el cron.
- **Verificación:** sin secreto → `{"ok":true,"fecha":…}` sin recuentos. Con `CRON_SECRET` de prueba: sin cabecera → 401, secreto incorrecto → 401, secreto correcto → 200.
- **Acción pendiente (tuya):** crear la variable `CRON_SECRET` en Vercel. Vercel la envía sola en las llamadas del cron.

### V-07: Entradas de la cuenta sin límite al crear el perfil
- **Gravedad:** BAJO
- **Ubicación:** `app/page.tsx` (`cargarPerfil`, `enviar`)
- **Riesgo:** `full_name` (que controla la persona) se guardaba como nombre público sin límite de longitud. El precio y el nombre del bar no se revisaban antes de enviarlos.
- **Corrección:** el nombre inicial se recorta a 40 caracteres (o "Cazador novato" si tiene menos de 2), y precio (0,50–15 €) y nombre del bar (2–60) se validan antes de enviar. **Esto es solo una ayuda:** la validación que cuenta es la de la base de datos (`supabase/seguridad.sql`, apartado 2c), porque cualquiera puede llamar a la API de Supabase directamente.
- **Verificación:** compila; los valores de la interfaz ya estaban dentro de esos rangos.

### V-08: Permisos de escritura del rol anónimo y funciones de administración ejecutables sin sesión
- **Gravedad:** BAJO (hoy mitigado por RLS)
- **Ubicación:** configuración de Supabase (no está en el repo); `supabase/cuentas.sql`
- **Riesgo:** las sondas con la clave `anon` muestran que el rol anónimo tiene permiso de tabla para `UPDATE`/`DELETE` en `bares`, `resenas` y `notas` (PostgREST responde 200, no "permission denied"). Hoy solo le para RLS: si alguien añadiera por error una política permisiva, se podría escribir sin iniciar sesión. Las funciones de `cuentas.sql` (`admin_quitar_foto`, `admin_listar_usuarios`, etc.) se pueden ejecutar sin sesión, aunque comprueban `es_admin()` y responden "Solo administradores" o una lista vacía.
- **Corrección propuesta (sin aplicar):** `supabase/seguridad.sql`, apartados 2a y 2b. Quita a `anon` los permisos de escritura y la ejecución de todas las `admin_*`.
- **Verificación hecha:** las sondas con un UUID inexistente devuelven filas vacías; `es_admin`, `admin_borrar_bar`, `admin_borrar_resena` y `admin_renombrar_bar` → `permission denied`; `admin_quitar_foto` → "Solo administradores"; `PATCH perfiles` → `permission denied`; `admins` → no visible; esquema OpenAPI → "Only the service_role API key can be used".

### V-09: Falta de validación en el servidor (precio, formato, nombres, coordenadas)
- **Gravedad:** MEDIO (no confirmado: no se pudo ver el esquema)
- **Ubicación:** tablas `resenas`, `bares`, `perfiles` (su SQL no está en el repo)
- **Riesgo:** si no hay restricciones `CHECK`, una persona registrada puede enviar por la API precios de 0,01 € o 9.999 €, formatos o tapas inventados, nombres enormes o coordenadas imposibles. Eso afecta al ranking, a los "chollos" y a la puntuación.
- **Corrección propuesta (sin aplicar):** `supabase/seguridad.sql`, apartado 2c. Son restricciones `NOT VALID` (no revisan las filas ya existentes) y se comprobó que todos los datos actuales las cumplen: precios entre 1 y 4,50 €, formatos y tapas dentro de la lista, nombres de 3 a 28 caracteres.

### Revisados sin problemas encontrados (INFORMATIVO)
| Área | Resultado |
|---|---|
| Inyección SQL | No hay SQL en el cliente; todo pasa por PostgREST/RPC con parámetros. Las funciones SQL del repo usan parámetros tipados y `set search_path = public` |
| XSS en React | Todo el contenido de usuario (nombres, notas) se pinta con JSX, que lo escapa. No hay `innerHTML` salvo el JSON-LD (corregido) y el registro del service worker (texto fijo) |
| CSRF | No hay cookies de sesión ni Server Actions: la sesión va en `Authorization: Bearer` desde `localStorage`. No aplica |
| SSRF | El único `fetch` del servidor es a Google Fonts con URL fija (`lib/imagenSocial.tsx`) |
| Path traversal / LFI / RFI / RCE | No se leen ficheros a partir de datos de usuario. `[slug]` solo se usa para sacar un UUID con una expresión regular; las pruebas con `<script>` y `../../etc/passwd` devuelven 404 |
| Redirección abierta | `?bar=` solo se compara con IDs de bares; `redirectTo` de OAuth es `window.location.origin`. Prueba con `?bar=https://evil.com`: sin redirección |
| IDOR | Las escrituras y borrados dependen de RLS (`notas`: `user_id = auth.uid() or es_admin()`, comprobado en `notas.sql`) |
| Panel `/admin` | Es solo interfaz: los datos y acciones de administración los protege la base de datos (`es_admin()`). Sin sesión muestra "Entra en Birradar…". Ahora además no se cachea y no se puede meter en un iframe |
| Secretos | `.env*` está en `.gitignore`. Se revisó el historial completo de git (32 commits) buscando JWT, `service_role` y secretos: nada. La clave `anon` y el token de Mapbox son públicos por diseño |
| Contraseñas y hash | Las gestiona Supabase Auth (bcrypt). La app pide un mínimo de 8 caracteres |
| CORS | No hay endpoints propios con CORS; Supabase gestiona el suyo |
| Logs | No se registran datos personales; los errores de cliente van a la consola del propio navegador |
| HTTPS/TLS | Lo sirve Vercel con HSTS de 2 años |

## 3b. Auditoría de la base de datos (con acceso de administrador)

Se ejecutó la PARTE 1 de `supabase/seguridad.sql` y el *Security Advisor* de Supabase sobre el proyecto `BIRRABAR`. Todo lo encontrado se corrigió con la migración `endurecimiento_seguridad_2026_12`, aplicada en producción y guardada en `supabase/migraciones/2026-12-14_endurecimiento_seguridad.sql`.

### V-10: Puntos ilimitados falseando la fecha de los precios
- **Gravedad:** ALTO (integridad del ranking y los puntos)
- **Ubicación:** permisos de columna de `resenas` + trigger `dar_xp_por_resena`
- **Riesgo:** el usuario con sesión podía enviar `fecha` al insertar un precio. El límite de "un precio por bar cada 20 horas" y el bonus por precio antiguo se calculan con esa columna. Con fechas falsas, alguien podía sumar puntos sin límite y encabezar el ranking, o dejar un precio "actualizado" con una fecha futura. **No hay rastro de que se haya usado:** no hay precios con fecha futura ni anterior al proyecto.
- **Corrección:** `authenticated` solo puede escribir en `resenas` las columnas que usa la app (`id_bar, formato, precio, marca, tapa, terraza, servicio, user_id`). `fecha`, `xp_ganado`, `procesada` e `id_usuario` las pone la base de datos.
- **Verificación:** con un usuario simulado, el intento con `fecha = 2000-01-01` queda bloqueado y el precio normal se guarda con sus puntos.

### V-11: Tabla `usuarios` sin RLS y escribible por cualquiera
- **Gravedad:** MEDIO
- **Ubicación:** `public.usuarios` (tabla antigua, vacía, que la app no usa). El Security Advisor la marcaba como ERROR.
- **Riesgo:** cualquier visitante sin sesión podía insertar, modificar o borrar filas: basura sin límite y uso de espacio. Hoy no había datos que filtrar.
- **Corrección:** RLS activado y todos los permisos retirados a `anon` y `authenticated`. No se ha borrado la tabla: tiene una clave ajena desde `resenas.id_usuario`. Si confirmas que no la necesitas, se puede eliminar más adelante.
- **Verificación:** `INSERT` y `DELETE` anónimos → `permission denied`.

### V-12: Columnas sensibles escribibles en `bares` y `notas`
- **Gravedad:** BAJO
- **Riesgo:** al crear un bar se podían rellenar `bloqueado`, `precio_oficial`, `marca_oficial` o el `id`.
- **Corrección:** `bares` solo admite `nombre, latitud, longitud` y `notas` solo `id_bar, user_id, texto` (la fecha `creado` ya la fijaba un trigger).

### Comprobado como correcto
- `resenas` y `notas`: la política de INSERT exige `user_id = auth.uid()`. **Nadie puede publicar a nombre de otro** (probado).
- `perfiles`: `authenticated` solo puede escribir `nombre` y `avatar_url`. **Nadie puede subirse los puntos** (probado). Por eso el apartado 2d del script no era necesario.
- No hay políticas de UPDATE/DELETE en `bares` ni `resenas`: solo el administrador, a través de funciones que comprueban `es_admin()`. Editar o borrar lo ajeno → bloqueado (probado).
- `admins`: RLS sin políticas (nadie la lee ni la escribe por la API).

### Estado tras la migración (V-08 y V-09 aplicadas)
- `anon` ya no tiene permisos de escritura en ninguna tabla.
- Las funciones `admin_*` solo se pueden ejecutar con sesión (y siguen comprobando `es_admin()`). Las funciones de trigger ya no se pueden llamar por `/rpc`.
- `nivel_para_xp` tiene un `search_path` fijo.
- Están activas las restricciones `CHECK` de precio, formato, tapa, marca, nombres, coordenadas y foto.
- **Prueba funcional** (usuario simulado, transacción deshecha al final, sin datos guardados ni notificaciones enviadas): crear bar, precio y nota → OK; puntos +10 → OK; ranking → OK. Los 9 abusos probados quedan bloqueados: fecha falsa, precio a nombre de otro, precio de 999 €, columna `bloqueado`, subirse los puntos, editar bares ajenos, borrar precios ajenos, funciones de administración sin serlo y tabla `usuarios`.
- `www.birradar.es` sigue cargando los 16 bares.
- Avisos del Security Advisor que quedan, **a propósito**: `ranking_semanal` es pública (el ranking se ve sin sesión); `admin_*` y `es_admin` se pueden ejecutar con sesión (la app las necesita y comprueban permisos por dentro); `pg_net` está en el esquema `public` (moverla puede romper las notificaciones).

### Pendiente fuera del código
- **Leaked password protection** está desactivada en Supabase Auth: Authentication → Policies/Passwords.
- **Notificaciones por ntfy:** `avisar_movil` publica en un tema **público** de ntfy.sh, protegido solo porque su nombre es difícil de adivinar. Quien conozca el nombre puede leer los avisos (nombres, notas, precios) y mandarte avisos falsos con enlaces. Recomendación: usar un tema reservado con token de acceso, o cambiar el nombre del tema.
- **`CRON_SECRET` en Vercel** (V-06).

## 4. Pruebas realizadas

| Prueba | Tipo | Resultado |
|---|---|---|
| `npm audit` antes / después | SCA | 18 (2 críticas, 8 altas) → **0** |
| `npx tsc --noEmit` | SAST / tipos | OK |
| `npm run lint` | SAST | 7 errores, todos **ya existían** antes de los cambios (reglas de estilo `react-hooks/set-state-in-effect` y `purity`, no de seguridad). Los cambios quitan 1 aviso y no añaden ninguno |
| `npm run build` (Next 16.5.1) | Compilación | OK, 11 rutas |
| Revisión manual de los 40 ficheros versionados y búsqueda de funciones peligrosas (`dangerouslySetInnerHTML`, `eval`, `innerHTML`, `window.open`, `process.env`) | SAST | Ver sección 3 |
| Búsqueda de secretos en el historial de git | SAST | Nada |
| Pruebas unitarias de `jsonParaScript` y `avatarSeguro` | Unitario | Todas OK |
| Cabeceras HTTP en `next start` | DAST | Todas presentes, sin `X-Powered-By` |
| `/api/keepalive` sin secreto, con secreto incorrecto y con el correcto | DAST | 401 / 401 / 200; sin datos internos |
| Slugs maliciosos y `?bar=` externo | DAST | 404 / sin redirección |
| Navegación por todas las páginas con la CSP activa | DAST | Sin violaciones; mapa y datos cargan |
| Sondas con la clave `anon` contra Supabase (lecturas, `PATCH`/`DELETE` con UUID inexistente, RPC de administración) | DAST (no destructivo) | Ver V-08 |

**Pruebas que no se hicieron, a propósito:** escrituras reales en producción, creación de cuentas e intentos de fuerza bruta contra Supabase Auth. Habrían modificado datos reales o necesitaban crear cuentas, y eso queda fuera de lo autorizado. Tampoco se pudo usar `Prefer: tx=rollback` de PostgREST: el servidor no lo aplica, y la escritura se habría confirmado.

**Nota:** el error "Failed to register a ServiceWorker" que aparece en consola ocurre igual en `www.birradar.es` sin estos cambios. Es una limitación del navegador de pruebas, no de la CSP.

## 5. Tabla de estado

| ID | Vulnerabilidad | Gravedad | Estado |
|---|---|---|---|
| V-01 | Next.js 16.2.6 y dependencias con CVE (RCE en `next/og`, etc.) | Crítica | **Corregida** (verificada) |
| V-02 | XSS almacenado en JSON-LD (`/bar/[slug]`) | Alta | **Corregida** (verificada) |
| V-03 | Sin cabeceras de seguridad / clickjacking / `X-Powered-By` | Media | **Corregida** (verificada; CSP con `'unsafe-inline'` en scripts) |
| V-04 | Fotos de perfil con URL arbitraria | Media | **Corregida** en la app (verificada); `CHECK` en la base de datos pendiente de aplicar |
| V-05 | Enumeración de cuentas en el registro | Media/Baja | **Corregida** (revisión de código; sin prueba con cuentas reales) |
| V-06 | Cron: fuga de datos internos y comparación no constante | Baja | **Corregida** (verificada); `CRON_SECRET` creado en Vercel el 14/12 y producción redesplegada: `/api/keepalive` → 401 sin secreto |
| V-07 | Nombre de perfil sin límite; sin validación previa del precio | Baja | **Corregida** en el cliente; validación en servidor pendiente (V-09) |
| V-08 | Rol `anon` con permisos de escritura de tabla; `admin_*` ejecutables sin sesión | Baja | **Corregida** en producción (verificada) |
| V-09 | Sin validación de datos en la base de datos (confirmado: no existía) | Media | **Corregida** en producción (verificada) |
| V-10 | Puntos ilimitados falseando `fecha` en `resenas` | Alta | **Corregida** en producción (verificada) |
| V-11 | Tabla `usuarios` sin RLS, escribible por anónimos | Media | **Corregida** en producción (verificada) |
| V-12 | Columnas sensibles escribibles en `bares` / `notas` | Baja | **Corregida** en producción (verificada) |
| V-13 | Tema público de ntfy para avisos de administración | Baja | **Mitigada**: tema cambiado por uno aleatorio nuevo (migración `ntfy_tema_nuevo_2026_12`); sigue siendo un tema público de ntfy.sh |
| V-14 | Leaked password protection desactivada | Baja | **No aplicable**: solo existe en el plan Pro de Supabase y la organización está en el gratuito |
| R-01 | Historial de ubicación deducible de cada usuario | Media | **No corregida** (cambio de diseño, ver sección 7) |
| R-02 | Políticas RLS de `bares`, `resenas`, `perfiles` | — | **Verificadas**: correctas (sección 3b) |

## 6. Vulnerabilidades que no se han podido corregir

- **V-14, Leaked password protection:** necesita el plan Pro de Supabase. Mientras tanto, la app exige un mínimo de 8 caracteres. Se recomienda subir también ese mínimo en Supabase (Authentication → Providers → Email).
- **V-13, avisos por ntfy:** el tema nuevo es aleatorio, pero ntfy.sh sigue siendo un servicio público. Para cerrarlo del todo haría falta una cuenta de ntfy con un tema reservado y un token, guardado en Supabase Vault.
- **R-01, privacidad de la ubicación:** decisión de diseño pendiente (sección 7).

## 7. Riesgos residuales

- **R-01, privacidad de la ubicación (MEDIO):** la tabla `resenas` es pública con `user_id` y `fecha`, y para publicar un precio hay que estar a menos de 50–150 m del bar. Cualquiera puede cruzar `resenas` + `bares` + `perfiles` y saber **en qué bar estuvo una persona concreta, con nombre, y a qué hora**. La app usa `user_id` para la "corona" y los bares descubiertos, así que quitarlo es un cambio de diseño. Opciones: exponer una vista sin `user_id` (o con un identificador seudónimo), redondear `fecha` al día, o calcular "rey" y "descubiertos" en una función del servidor. Merece decidirlo, y mencionarlo en la política de privacidad (RGPD).
- **CSP con `'unsafe-inline'` en scripts:** ver V-03.
- **Ubicación falsificable:** la comprobación de "estás en el bar" se hace en el cliente con el GPS del navegador, y cualquiera puede mandar coordenadas falsas a la API. Es inherente al modelo; el límite de puntos por bar y día ya reduce el abuso.
- **Fuerza bruta e inicio de sesión:** dependen de los límites de Supabase Auth, que se configuran en el panel y no se pudieron revisar.
- **Página del cartel (`/cartel/[slug]`):** es pública aunque solo la enlaza el administrador. Solo muestra datos ya públicos; ahora está en `robots.txt` y tiene `noindex`.

## 8. Recomendaciones adicionales

1. **Configurar `CRON_SECRET`** en Vercel (Settings → Environment Variables). Con eso `/api/keepalive` solo responde al cron.
2. **Ejecutar `supabase/seguridad.sql`** (sección 6).
3. **Supabase Auth** (Authentication → Settings):
   - longitud mínima de contraseña 8 y "Leaked password protection" activada;
   - CAPTCHA (Turnstile o hCaptcha) en registro, inicio de sesión y recuperación;
   - revisar los límites de envío de correos y de OTP;
   - lista de "Redirect URLs" reducida a `https://www.birradar.es`.
4. **Token de Mapbox:** restringirlo por URL a `birradar.es` en la cuenta de Mapbox (es público, pero así no lo pueden gastar otros).
5. **Doble factor (MFA)** para las cuentas de administrador (Supabase admite TOTP).
6. **Dependencias:** activar Dependabot o Renovate y ejecutar `npm audit` en CI.
7. **RLS en el repositorio:** versionar todo el esquema (`supabase db dump --schema-only`) para que se pueda revisar y auditar.
8. **Privacidad (R-01):** decidir el modelo de exposición de `resenas`.

## 9. Ficheros modificados

| Fichero | Cambio |
|---|---|
| `package.json`, `package-lock.json` | Next 16.5.1, eslint-config-next 16.5.1, transitivas actualizadas |
| `next.config.ts` | Cabeceras de seguridad, CSP, `poweredByHeader: false`, `no-store` |
| `lib/seguridad.ts` (nuevo) | `jsonParaScript`, `avatarSeguro` |
| `app/bar/[slug]/page.tsx`, `app/canas-baratas/page.tsx` | JSON-LD escapado |
| `app/page.tsx` | Avatar y nombre del perfil saneados; validación del precio antes de enviar |
| `app/components/Perfil.tsx`, `NotasBar.tsx`, `FichaBar.tsx`, `app/admin/page.tsx` | Avatares saneados |
| `app/components/Acceso.tsx` | Registro sin enumeración de cuentas |
| `app/api/keepalive/route.ts` | Sin fuga de datos; comparación en tiempo constante |
| `app/robots.ts` | `/cartel/` excluido |
| `supabase/seguridad.sql` (nuevo) | Consultas de auditoría de la base de datos (PARTE 1, reutilizable) |
| `supabase/migraciones/2026-12-14_endurecimiento_seguridad.sql` (nuevo) | Migración **aplicada** en producción |
