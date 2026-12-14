// Utilidades de seguridad compartidas.

/**
 * Serializa datos para un <script type="application/ld+json">.
 * JSON.stringify no escapa "<", así que un nombre de bar como
 * `</script><script>…` cerraría la etiqueta y ejecutaría código (XSS almacenado).
 * Escapamos <, >, & y los separadores de línea U+2028/U+2029.
 */
export function jsonParaScript(datos: unknown): string {
  return JSON.stringify(datos)
    .replace(/</g, "\\u003c")
    .replace(/>/g, "\\u003e")
    .replace(/&/g, "\\u0026")
    .replace(/\u2028/g, "\\u2028")
    .replace(/\u2029/g, "\\u2029");
}

/**
 * Las fotos de perfil solo pueden venir de Google (inicio de sesión con Google).
 * Cualquier otra URL (puesta a mano en los metadatos de la cuenta) se descarta:
 * evita imágenes de rastreo que verían la IP de quien mira el ranking o las notas.
 */
export function avatarSeguro(url: string | null | undefined): string {
  if (!url) return "";
  try {
    const u = new URL(url);
    return u.protocol === "https:" && (u.hostname === "googleusercontent.com" || u.hostname.endsWith(".googleusercontent.com"))
      ? u.toString()
      : "";
  } catch {
    return "";
  }
}
