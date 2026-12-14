import { timingSafeEqual } from 'node:crypto'
import { supabase } from '@/lib/supabase'

// Nunca cachear: cada llamada tiene que llegar de verdad a Supabase
export const dynamic = 'force-dynamic'

// Comparación en tiempo constante (no da pistas del secreto midiendo tiempos)
function mismoTexto(a: string, b: string) {
  const x = Buffer.from(a)
  const y = Buffer.from(b)
  return x.length === y.length && timingSafeEqual(x, y)
}

// Vercel Cron llama a esta ruta una vez al día (ver vercel.json).
// Hace consultas pequeñas a la base de datos para que Supabase
// vea actividad y no pause el proyecto por inactividad.
export async function GET(request: Request) {
  // Si defines CRON_SECRET en Vercel, solo el cron puede llamar a esta ruta
  const secret = process.env.CRON_SECRET
  if (secret && !mismoTexto(request.headers.get('authorization') ?? '', `Bearer ${secret}`)) {
    return new Response('Unauthorized', { status: 401 })
  }

  let ok = true
  for (const tabla of ['bares', 'resenas', 'perfiles'] as const) {
    const { error } = await supabase.from(tabla).select('id', { count: 'exact', head: true })
    if (error) {
      ok = false
      // El detalle del error se queda en los logs del servidor, no en la respuesta pública
      console.error(`keepalive ${tabla}:`, error.message)
    }
  }

  // Sin recuentos ni mensajes internos: la ruta puede ser pública si no hay CRON_SECRET
  return Response.json({ ok, fecha: new Date().toISOString() }, { status: ok ? 200 : 500 })
}
