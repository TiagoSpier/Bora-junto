// BORA JUNTO: Edge Function "push" — entrega a notificação no celular (Web Push).
// Chamada pelo banco (função push_enviar). As chaves ficam na tabela push_config.
import webpush from "npm:web-push@3.6.7";
import { createClient } from "npm:@supabase/supabase-js@2";

const sb = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!);
let cfg: Record<string, string> | null = null;

async function config() {
  if (cfg) return cfg;
  const { data, error } = await sb.from("push_config").select("k, v");
  if (error) throw error;
  cfg = Object.fromEntries((data ?? []).map((r) => [r.k, r.v]));
  webpush.setVapidDetails("https://tiagospier.github.io/Bora-junto/", cfg.vapid_public, cfg.vapid_private);
  return cfg;
}

Deno.serve(async (req) => {
  try {
    const c = await config();
    if (req.headers.get("x-hook") !== c.hook_secret) return new Response("não autorizado", { status: 401 });
    const { uid, titulo, corpo, url, tag } = await req.json();
    const { data: subs } = await sb.from("push_subs").select("*").eq("user_id", uid);
    if (!subs?.length) return new Response("sem celular");
    const { count } = await sb.from("notifications").select("id", { count: "exact", head: true }).eq("user_id", uid).eq("read", false);
    const payload = JSON.stringify({ titulo, corpo, url, tag, n: count ?? 0 });
    let ok = 0;
    await Promise.all(subs.map(async (s) => {
      try {
        await webpush.sendNotification({ endpoint: s.endpoint, keys: { p256dh: s.p256dh, auth: s.auth } }, payload, { TTL: 86400, urgency: "high" });
        ok++;
      } catch (e) {
        const st = (e as { statusCode?: number }).statusCode;
        if (st === 404 || st === 410) await sb.from("push_subs").delete().eq("endpoint", s.endpoint); // celular desinstalou ou desativou
      }
    }));
    return new Response(JSON.stringify({ enviados: ok }), { headers: { "Content-Type": "application/json" } });
  } catch (e) {
    return new Response("erro: " + (e as Error).message, { status: 500 });
  }
});
