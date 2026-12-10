// Bora Junto: service worker simples (rede primeiro, cache como reserva)
const CACHE = 'bora-junto-v17';
const BASE = ['./', 'index.html', 'manifest.json', 'icon-192.png', 'icon-512.png', 'foto-capa.jpg', 'foto-trilha.jpg', 'foto-cachoeira.jpg', 'foto-camping.jpg', 'foto-passeio.jpg', 'foto-viagem.jpg'];
self.addEventListener('install', e => {
  e.waitUntil(caches.open(CACHE).then(c => Promise.all(BASE.map(u => c.add(u).catch(() => {})))));
  self.skipWaiting();
});
self.addEventListener('activate', e => {
  e.waitUntil(caches.keys().then(ks => Promise.all(ks.filter(k => k !== CACHE).map(k => caches.delete(k)))).then(() => self.clients.claim()));
});
self.addEventListener('fetch', e => {
  const r = e.request;
  if (r.method !== 'GET' || new URL(r.url).origin !== location.origin) return; // Supabase e CDN passam direto
  e.respondWith(fetch(r, {cache: 'no-cache'}).then(res => { // confere sempre se há versão nova
    const copia = res.clone(); caches.open(CACHE).then(c => c.put(r, copia)); return res;
  }).catch(() => caches.match(r).then(m => m || caches.match('index.html'))));
});

// ---------- Notificações no celular (push) ----------
self.addEventListener('push', e => {
  let d = {};
  try { d = e.data ? e.data.json() : {}; } catch (x) { d = {corpo: e.data && e.data.text()}; }
  const tarefas = [self.registration.showNotification(d.titulo || 'Bora Junto', {
    body: d.corpo || 'Você tem um aviso novo.',
    icon: 'icon-192.png', badge: 'icon-192.png', lang: 'pt-BR',
    tag: d.url || d.tag || 'bora-junto', renotify: true,
    data: {url: d.url || './'}
  })];
  if (self.navigator && 'setAppBadge' in self.navigator && d.n != null) tarefas.push(d.n ? self.navigator.setAppBadge(d.n) : self.navigator.clearAppBadge());
  e.waitUntil(Promise.all(tarefas).catch(() => {}));
});
self.addEventListener('notificationclick', e => {
  e.notification.close();
  const alvo = new URL(e.notification.data && e.notification.data.url || './', self.registration.scope).href;
  e.waitUntil(self.clients.matchAll({type: 'window', includeUncontrolled: true}).then(cs => {
    const c = cs.find(x => x.url.startsWith(self.registration.scope));
    if (c) { c.postMessage({abrir: alvo}); return c.focus(); }
    return self.clients.openWindow(alvo);
  }));
});
