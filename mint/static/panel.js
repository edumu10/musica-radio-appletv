"use strict";

const $ = (sel, raiz = document) => raiz.querySelector(sel);
const $$ = (sel, raiz = document) => [...raiz.querySelectorAll(sel)];

async function api(ruta, datos) {
  const opciones = datos === undefined ? {} : {
    method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify(datos),
  };
  const r = await fetch(ruta, opciones);
  let cuerpo = {};
  try { cuerpo = await r.json(); } catch (_) { /* sin JSON */ }
  if (!r.ok || cuerpo.ok === false) throw new Error(cuerpo.error || `Error ${r.status}`);
  return cuerpo;
}

let toastTimer;
function aviso(texto, bien = false) {
  const t = $("#toast");
  t.textContent = texto;
  t.className = bien ? "bien" : "";
  t.hidden = false;
  clearTimeout(toastTimer);
  toastTimer = setTimeout(() => { t.hidden = true; }, 5000);
}

async function accion(ruta, datos, ok) {
  try { await api(ruta, datos); if (ok) aviso(ok, true); refrescar(); return true; }
  catch (e) { aviso(e.message); return false; }
}

// ------------------------------------------------------------------ pestañas
function abrirPestana(nombre) {
  $$("#pestanas button").forEach(b => b.classList.toggle("activa", b.dataset.p === nombre));
  $$(".pagina").forEach(p => p.classList.toggle("activa", p.id === nombre));
  history.replaceState(null, "", "#" + nombre);
  if (nombre === "mantenimiento") cargarInfo();
  if (nombre === "historial") cargarHistorial();
  if (nombre === "realdebrid" && !rdTorrents.length) rdCargarTorrents(false);
}
$$("#pestanas button").forEach(b => b.addEventListener("click", () => abrirPestana(b.dataset.p)));
$("#banner-clave a").addEventListener("click", e => { e.preventDefault(); abrirPestana("mantenimiento"); });

// ------------------------------------------------------------------ ajustes iniciales
async function cargarAjustes() {
  const a = await api("/api/ajustes");
  $("#banner-clave").hidden = !!(a.usuario || a.clave_puesta);
  $("#yt-calidad").innerHTML = a.calidades.map(c => `<option>${c}</option>`).join("");
  $("#yt-calidad").value = a.youtube.calidad;
  $("#yt-carpeta").value = a.youtube.carpeta;
  $("#yt-lista").checked = a.youtube.lista_completa;
  $("#yt-subs").checked = a.youtube.subtitulos;
  $("#sp-carpeta").value = a.spotify.carpeta;
  $("#sp-min").value = a.spotify.min_pistas;
  copias = a.espejo.copias || [];
  pintarCopias();
  const r = a.realdebrid;
  $$("input[name=rd-destino]").forEach(x => { x.checked = x.value === r.destino; });
  for (const k of ["pelis", "series", "otra"]) $("#rd-" + k).value = r[k] || "";
  $("#rd-plex").checked = r.plex; $("#rd-identificar").checked = r.identificar;
  $("#rd-subcarpeta").checked = r.subcarpeta; $("#rd-simultaneas").value = r.simultaneas;
  $("#rd-token").placeholder = r.token_puesto ? "Token guardado (escribe otro para cambiarlo)" : "API token de Real-Debrid";
  $("#rd-tmdb-estado").textContent = r.tmdb_puesta ? "✔ clave guardada" : "sin clave (se usa IMDb)";
  $("#mt-auto").checked = a.mantenimiento.auto_actualizar;
  $("#es-hora").value = a.espejo.automatico || "";
  $("#es-max").value = a.espejo.max_borrados;
  $("#es-excluir").value = (a.espejo.excluir || []).join(", ");
}

// ------------------------------------------------------------------ YouTube
if (navigator.clipboard && navigator.clipboard.readText) {
  $("#yt-pegar").hidden = false;
  $("#yt-pegar").addEventListener("click", async () => {
    try { $("#yt-url").value = (await navigator.clipboard.readText()).trim(); } catch (_) { /* sin permiso */ }
  });
}
async function descargarYouTube() {
  try {
    const r = await api("/api/youtube/descargar", {
      url: $("#yt-url").value, carpeta: $("#yt-carpeta").value, calidad: $("#yt-calidad").value,
      lista_completa: $("#yt-lista").checked, subtitulos: $("#yt-subs").checked,
      audio: $("#yt-audio").checked,
    });
    $("#yt-url").value = "";
    aviso(r.anadidos === 1 ? "Añadido a la cola" : `${r.anadidos} enlaces añadidos a la cola`, true);
    refrescar();
  } catch (e) { aviso(e.message); }
}
$("#yt-descargar").addEventListener("click", descargarYouTube);
$("#yt-url").addEventListener("keydown", e => { if (e.key === "Enter" && !e.shiftKey) { e.preventDefault(); descargarYouTube(); } });
$("#yt-limpiar").addEventListener("click", () => accion("/api/youtube/cola/limpiar", {}));
$("#yt-recuperar").addEventListener("click", () => accion("/api/youtube/recuperar", {}, "Copiando y comprobando…"));
$("#yt-cola").addEventListener("click", e => {
  const b = e.target.closest("button[data-quitar]");
  if (b) accion("/api/youtube/cola/quitar", { id: b.dataset.quitar });
});

let ultimaColaYT = "";
function pintarColaYouTube(items) {
  const clave = JSON.stringify(items);
  if (clave === ultimaColaYT) return;
  ultimaColaYT = clave;
  $("#yt-cola-caja").hidden = !items.length;
  const pend = items.filter(i => i.estado === "en cola").length;
  $("#yt-cola-cuenta").textContent = pend ? `· ${pend} esperando` : "";
  $("#yt-cola").innerHTML = items.map(i => `
    <li><span class="chip ${esc(i.estado.replace(" ", ""))}">${esc(i.estado)}</span>
      <span class="que">${esc(i.url)}<span class="sub">${esc(i.calidad)} · ${esc(i.carpeta)}${i.resultado ? " · " + esc(i.resultado) : ""}</span></span>
      ${i.estado === "hecho" ? "" : `<button class="sec" data-quitar="${esc(i.id)}">${i.estado === "descargando" ? "Cancelar" : "Quitar"}</button>`}
    </li>`).join("");
}
$("#yt-cancelar").addEventListener("click", () => accion("/api/youtube/cancelar", {}));

// ------------------------------------------------------------------ Spotify
let albumes = [];
let marcados = new Set();
let firmaLista = "";
let ultimaClaveAlbumes = "";
const ETIQUETAS = { si: "✔ ya está", quizas: "≈ parecido", "": "" };

function buscarSpotify() {
  accion("/api/spotify/buscar", {
    artista: $("#sp-artista").value, carpeta: $("#sp-carpeta").value,
    min_pistas: $("#sp-min").value, limite: $("#sp-limite").value,
  });
}
$("#sp-buscar").addEventListener("click", buscarSpotify);
$("#sp-artista").addEventListener("keydown", e => { if (e.key === "Enter") buscarSpotify(); });
$("#sp-cancelar").addEventListener("click", () => accion("/api/spotify/cancelar", {}));

$$("[data-sel]").forEach(b => b.addEventListener("click", () => {
  const modo = b.dataset.sel;
  marcados = new Set(albumes.filter(a => modo === "todos" || (modo === "faltan" && !a.estado)).map(a => a.id));
  pintarAlbumes();
}));

$("#sp-tabla tbody").addEventListener("click", e => {
  const fila = e.target.closest("tr");
  if (!fila || spotifyOcupado) return;
  const id = fila.dataset.id;
  marcados.has(id) ? marcados.delete(id) : marcados.add(id);
  pintarAlbumes();
});

$("#sp-descargar").addEventListener("click", () => {
  const elegidos = albumes.filter(a => marcados.has(a.id));
  const pistas = elegidos.reduce((s, a) => s + (a.pistas || 0), 0);
  const texto = `¿Descargar ${elegidos.length} álbum(es)` + (pistas ? ` (${pistas} canciones)` : "") +
                ` en\n${$("#sp-carpeta-artista").textContent}?`;
  if (confirm(texto)) accion("/api/spotify/descargar", { ids: [...marcados] });
});

function recibirAlbumes(resultado) {
  const nuevos = resultado ? resultado.albumes : [];
  const firma = resultado ? resultado.artista + "|" + resultado.carpeta + "|" + nuevos.map(a => a.id).join(",") : "";
  if (firma !== firmaLista) {
    firmaLista = firma;
    marcados = new Set(nuevos.filter(a => !a.estado).map(a => a.id));
  }
  const clave = JSON.stringify(nuevos) + spotifyOcupado;
  if (clave === ultimaClaveAlbumes) return;  // nada nuevo: no se repinta la tabla
  ultimaClaveAlbumes = clave;
  albumes = nuevos;
  $("#sp-lista-caja").hidden = !albumes.length;
  if (!albumes.length) return;
  const presentes = albumes.filter(a => a.estado).length;
  $("#sp-titulo").textContent = `${resultado.artista} — ${albumes.length} álbumes/EPs, ${presentes} ya en la biblioteca`;
  $("#sp-carpeta-artista").textContent = resultado.carpeta;
  pintarAlbumes();
}

function esc(t) {
  return String(t ?? "").replace(/[&<>"']/g, c => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" }[c]));
}

function pintarAlbumes() {
  $("#sp-tabla tbody").innerHTML = albumes.map(a => `
    <tr data-id="${esc(a.id)}" class="${a.estado ? "presente" : ""}">
      <td class="num"><input type="checkbox" ${marcados.has(a.id) ? "checked" : ""} ${spotifyOcupado ? "disabled" : ""} tabindex="-1"></td>
      <td>${esc(a.nombre)}</td><td>${esc(a.tipo)}</td><td class="num">${esc(a.anio)}</td>
      <td class="num">${a.pistas || ""}</td><td class="num">${ETIQUETAS[a.estado] ?? ""}</td>
    </tr>`).join("");
  $("#sp-cuenta").textContent = `${marcados.size} de ${albumes.length} marcados`;
  $("#sp-descargar").disabled = spotifyOcupado || !marcados.size;
  $("#sp-descargar").textContent = marcados.size ? `Descargar (${marcados.size})` : "Descargar";
  $$("[data-sel]").forEach(b => { b.disabled = spotifyOcupado; });
}

// ------------------------------------------------------------------ Copia espejo
let copias = [];
let espejoOcupado = false;

function pintarCopias() {
  $("#es-copias").innerHTML = copias.map((c, i) => `
    <div class="tarjeta copia" data-i="${i}">
      <h2><input class="nombre" type="text" value="${esc(c.nombre)}" placeholder="Nombre de la copia" data-campo="nombre">
          <button class="sec quitar" data-accion="quitar">Quitar</button></h2>
      <div class="fila-rutas">
        <label>Origen
          <input type="text" spellcheck="false" list="es-sugerencias" data-campo="origen"
                 value="${esc(c.origen)}" placeholder="/media/mint/…">
        </label>
        <span class="flecha">→</span>
        <label>Destino
          <input type="text" spellcheck="false" list="es-sugerencias" data-campo="destino"
                 value="${esc(c.destino)}" placeholder="Escribe o elige la carpeta de destino">
        </label>
      </div>
      <div class="botones">
        <label class="check"><input type="checkbox" data-campo="auto" ${c.auto ? "checked" : ""}> Incluir en la copia automática</label>
        <span style="flex:1"></span>
        <button class="sec" data-accion="simular" ${espejoOcupado ? "disabled" : ""}>Simular</button>
        <button data-accion="copiar" ${espejoOcupado ? "disabled" : ""}>Copiar ahora</button>
      </div>
    </div>`).join("") || '<div class="tarjeta sub">No hay copias. Pulsa «Añadir otra copia».</div>';
}

// Lo que se escribe se guarda en la lista al momento (sin repintar, para no perder el cursor)
$("#es-copias").addEventListener("input", e => {
  const caja = e.target.closest(".copia");
  const campo = e.target.dataset.campo;
  if (!caja || !campo) return;
  const c = copias[Number(caja.dataset.i)];
  c[campo] = e.target.type === "checkbox" ? e.target.checked : e.target.value;
  $("#es-guardado").textContent = "Hay cambios sin guardar";
  if (campo === "origen" || campo === "destino") sugerir(e.target.value);
});
document.addEventListener("input", e => { if (e.target.matches("[data-sugerir]")) sugerir(e.target.value); });
document.addEventListener("focusin", e => { if (e.target.matches("[data-sugerir]")) sugerir(e.target.value || "/"); });
$("#es-copias").addEventListener("focusin", e => {
  if (e.target.dataset.campo === "origen" || e.target.dataset.campo === "destino") sugerir(e.target.value || "/");
});

let ultimaSugerencia = null;
async function sugerir(ruta) {
  const base = ruta.endsWith("/") ? ruta : ruta.slice(0, ruta.lastIndexOf("/") + 1);
  if (!base.startsWith("/") || base === ultimaSugerencia) return;
  ultimaSugerencia = base;
  try {
    const lista = await api("/api/subcarpetas?ruta=" + encodeURIComponent(base));
    $("#es-sugerencias").innerHTML = lista.map(r => `<option value="${esc(r)}">`).join("");
  } catch (_) { /* sin sugerencias */ }
}

$("#es-copias").addEventListener("click", async e => {
  const boton = e.target.closest("button[data-accion]");
  if (!boton) return;
  const i = Number(boton.closest(".copia").dataset.i);
  const c = copias[i];
  const accion = boton.dataset.accion;
  if (accion === "quitar") {
    if (!confirm(`¿Quitar la copia «${c.nombre || c.origen}» de la lista?\n(No se borra ningún archivo.)`)) return;
    copias.splice(i, 1);
    pintarCopias();
    guardarEspejo(true);
    return;
  }
  if (!c.destino || !c.destino.startsWith("/")) { aviso("Escribe la carpeta de destino (empieza por /)."); return; }
  if (accion === "copiar" && !confirm(`«${c.nombre}»: se va a dejar\n${c.destino}\nigual que\n${c.origen}\n\n` +
      "Lo que no esté en el origen se BORRARÁ del destino. ¿Seguir?")) return;
  if (!await guardarEspejo(false)) return;
  accion_ejecutar(copias[i].id, accion === "simular");
});

function accion_ejecutar(id, simulacion) {
  accion("/api/espejo/ejecutar", { id, simulacion });
}

$("#es-anadir").addEventListener("click", () => {
  copias.push({ id: "", nombre: "", origen: "", destino: "", auto: false });
  pintarCopias();
  const ultima = $$("#es-copias .copia").pop();
  if (ultima) { $(".nombre", ultima).focus(); ultima.scrollIntoView({ behavior: "smooth", block: "center" }); }
});
$("#es-cancelar").addEventListener("click", () => accion("/api/espejo/cancelar", {}));
$("#es-guardar").addEventListener("click", () => guardarEspejo(true));

async function guardarEspejo(mostrar) {
  try {
    const r = await api("/api/espejo/ajustes", {
      copias, automatico: $("#es-hora").value, max_borrados: $("#es-max").value, excluir: $("#es-excluir").value,
    });
    copias = r.copias;  // el servidor pone id y nombre a las nuevas
    pintarCopias();
    $("#es-guardado").textContent = mostrar ? ($("#es-hora").value
      ? `✔ Guardado · copia automática cada día a las ${$("#es-hora").value}` : "✔ Guardado · copias solo a mano") : "";
    return true;
  } catch (e) { aviso(e.message); return false; }
}

// ------------------------------------------------------------------ Real-Debrid
let rdTorrents = [];
let rdMarcados = new Set();
let rdColaMarcados = new Set();

function rdAjustes() {
  return {
    destino: ($("input[name=rd-destino]:checked") || {}).value || "pelis",
    pelis: $("#rd-pelis").value, series: $("#rd-series").value, otra: $("#rd-otra").value,
    plex: $("#rd-plex").checked, identificar: $("#rd-identificar").checked,
    subcarpeta: $("#rd-subcarpeta").checked, simultaneas: $("#rd-simultaneas").value,
    tmdb_key: $("#rd-tmdb").value,
  };
}
async function rdGuardar(mostrar = true) {
  try {
    await api("/api/rd/ajustes", rdAjustes());
    if ($("#rd-tmdb").value) { $("#rd-tmdb").value = ""; $("#rd-tmdb-estado").textContent = "✔ clave guardada"; }
    if (mostrar) $("#rd-guardado").textContent = "✔ Guardado";
    return true;
  } catch (e) { aviso(e.message); return false; }
}
$("#rd-guardar").addEventListener("click", () => rdGuardar(true));
$$("input[name=rd-destino]").forEach(x => x.addEventListener("change", () => {
  $("#rd-subcarpeta").checked = x.value === "series";  // series en subcarpeta, películas sueltas
  rdGuardar(false);
}));
$("#rd-token-guardar").addEventListener("click", async () => {
  try {
    await api("/api/rd/ajustes", { token: $("#rd-token").value });
    $("#rd-token").value = "";
    $("#rd-token").placeholder = "Token guardado (escribe otro para cambiarlo)";
    rdCargarTorrents(true);
  } catch (e) { aviso(e.message); }
});

async function rdCargarTorrents(refrescar) {
  $("#rd-actualizar").disabled = true;
  $("#rd-tabla tbody").innerHTML = '<tr><td colspan="6" class="sub">Cargando torrents…</td></tr>';
  try {
    const r = await api("/api/rd/torrents" + (refrescar ? "?refrescar=1" : ""));
    rdTorrents = r.torrents;
    rdPintarTorrents();
  } catch (e) {
    $("#rd-tabla tbody").innerHTML = `<tr><td colspan="6" class="sub">${esc(e.message)}</td></tr>`;
  } finally { $("#rd-actualizar").disabled = false; }
}
$("#rd-actualizar").addEventListener("click", () => rdCargarTorrents(true));
$("#rd-filtro").addEventListener("input", rdPintarTorrents);

function rdPintarTorrents() {
  const q = $("#rd-filtro").value.trim().toLowerCase();
  const vis = rdTorrents.filter(t => !q || t.nombre.toLowerCase().includes(q));
  $("#rd-tabla tbody").innerHTML = vis.map(t => `
    <tr data-id="${esc(t.id)}">
      <td class="num"><input type="checkbox" ${rdMarcados.has(t.id) ? "checked" : ""} ${t.listo ? "" : "disabled"} tabindex="-1"></td>
      <td>${esc(t.nombre)}</td><td class="num">${esc(t.tamano)}</td><td class="num">${esc(t.estado)}</td>
      <td class="num">${esc(t.anadido)}</td>
      <td class="num">${t.listo ? '<button class="sec" data-archivos style="padding:3px 8px;font-size:12px">Archivos…</button>' : ""}</td>
    </tr>`).join("") || '<tr><td colspan="6" class="sub">No hay torrents.</td></tr>';
  rdActualizarMarcados();
}
function rdActualizarMarcados() {
  $("#rd-marcados").textContent = rdMarcados.size ? `${rdMarcados.size} marcados` : "";
  $("#rd-descargar").disabled = !rdMarcados.size;
}
$("#rd-tabla tbody").addEventListener("click", e => {
  const fila = e.target.closest("tr[data-id]");
  if (!fila) return;
  const id = fila.dataset.id;
  if (e.target.closest("[data-archivos]")) { rdAbrirArchivos(id); return; }
  const t = rdTorrents.find(x => x.id === id);
  if (!t || !t.listo) return;
  rdMarcados.has(id) ? rdMarcados.delete(id) : rdMarcados.add(id);
  $("input", fila).checked = rdMarcados.has(id);
  rdActualizarMarcados();
});

async function rdEnviar(datos) {
  if (!await rdGuardar(false)) return;
  try {
    const r = await api("/api/rd/descargar", datos);
    aviso(`${r.archivos} archivo(s) a la cola` + (r.identificar ? " · identificando películas…" : ""), true);
    refrescar();
    return true;
  } catch (e) { aviso(e.message); return false; }
}
$("#rd-descargar").addEventListener("click", async () => {
  if (await rdEnviar({ ids: [...rdMarcados] })) { rdMarcados.clear(); rdPintarTorrents(); }
});
$("#rd-enlaces-anadir").addEventListener("click", async () => {
  if (await rdEnviar({ enlaces: $("#rd-enlaces").value })) $("#rd-enlaces").value = "";
});

async function rdAbrirArchivos(tid) {
  if (!await rdGuardar(false)) return;
  try {
    const r = await api("/api/rd/archivos/" + encodeURIComponent(tid));
    const p = {
      tipo: "archivos", id: "arch-" + tid, titulo: r.nombre,
      items: r.archivos.map((a, i) => ({ n: i + 1, titulo: a.archivo, duracion: a.tamano, como: a.como })),
    };
    abrirPregunta("realdebrid", p);
    preguntaAbierta.tid = tid;
    $("#m-extra").innerHTML = `<label style="margin-top:8px">Título para Plex (opcional, p. ej. «Dune (2021)»)
      <input type="text" id="m-override" spellcheck="false"></label>
      <p class="sub" id="m-como"></p>`;
    preguntaAbierta.override = () => ($("#m-override") || {}).value || "";
    const como = async () => {
      try {
        const rr = await api(`/api/rd/archivos/${encodeURIComponent(tid)}?override=${encodeURIComponent(preguntaAbierta.override())}`);
        $("#m-como").textContent = "Se guardará como: " + rr.archivos.slice(0, 3).map(a => a.como).join(" · ") +
          (rr.archivos.length > 3 ? " …" : "");
      } catch (_) { /* nada */ }
    };
    let temp;
    $("#m-override").addEventListener("input", () => { clearTimeout(temp); temp = setTimeout(como, 500); });
    $("#m-como").textContent = "Se guardará como: " + r.archivos.slice(0, 3).map(a => a.como).join(" · ") +
      (r.archivos.length > 3 ? " …" : "");
  } catch (e) { aviso(e.message); }
}
async function rdDescargarArchivos(tid, numeros, override) {
  await rdEnviar({ tid, indices: numeros.map(n => n - 1), override });
}

// Películas que hay que identificar a mano
let ultimosPendientes = "";
const busquedaPend = {};
function pintarPendientes(pend) {
  const clave = JSON.stringify(pend);
  if (clave === ultimosPendientes) return;
  ultimosPendientes = clave;
  $("#rd-pendientes").innerHTML = pend.map(p => `
    <div class="tarjeta pendiente" data-pid="${esc(p.id)}">
      <h2>¿Qué película es?</h2>
      <div class="sub" style="overflow-wrap:anywhere">${esc(p.nombre)} · ${p.archivos} archivo(s)</div>
      ${p.error ? `<div class="sub" style="color:var(--mal)">Error al buscar: ${esc(p.error)}</div>` : ""}
      <div class="fila" style="margin-top:8px">
        <input type="text" data-campo="titulo" value="${esc(p.titulo)}" placeholder="Título">
        <input type="text" data-campo="anio" value="${esc(p.anio || "")}" placeholder="Año" style="max-width:80px">
        <button class="sec" data-pend="buscar">Buscar en ${esc(p.fuente)}</button>
      </div>
      <div class="lista">${p.candidatos.map((c, i) => `
        <label class="cand"><input type="radio" name="cand-${esc(p.id)}" value="${i}" ${i === 0 ? "checked" : ""}>
          ${c.poster ? `<img src="${esc(c.poster)}" alt="" loading="lazy">` : ""}
          <span><b>${esc(c.title)}</b> ${c.year ? `(${c.year})` : ""}
            ${c.original_title && c.original_title !== c.title ? `<span class="sub">· ${esc(c.original_title)}</span>` : ""}
            <span class="sub" style="display:block">${esc((c.overview || "").slice(0, 220))}</span></span>
        </label>`).join("") || '<div class="sub" style="padding:8px">Sin resultados. Corrige el título o el año y pulsa Buscar.</div>'}
      </div>
      <div class="botones derecha" style="margin-top:0">
        <button class="sec" data-pend="no">No descargar</button>
        <button class="sec" data-pend="sin">Descargar sin identificar</button>
        <button data-pend="usar" ${p.candidatos.length ? "" : "disabled"}>✔ Usar esta película</button>
      </div>
    </div>`).join("");
}
$("#rd-pendientes").addEventListener("click", async e => {
  const b = e.target.closest("button[data-pend]");
  if (!b) return;
  const caja = b.closest("[data-pid]");
  const id = caja.dataset.pid;
  if (b.dataset.pend === "buscar") {
    b.disabled = true; b.textContent = "Buscando…";
    await accion("/api/rd/identificar/buscar", {
      id, titulo: $("[data-campo=titulo]", caja).value, anio: $("[data-campo=anio]", caja).value });
    return;
  }
  const opcion = b.dataset.pend === "usar" ? ($("input[type=radio]:checked", caja) || {}).value : b.dataset.pend;
  if (opcion === undefined) return;
  accion("/api/rd/identificar/elegir", { id, opcion });
});

let ultimaColaRD = "";
function pintarRD(r) {
  if (!r) return;
  const c = r.cuenta;
  $("#rd-cuenta").textContent = c.error ? "✖ " + c.error
    : c.usuario ? `👤 ${c.usuario} · ${c.tipo} · caduca ${c.caduca}` : (c.token ? "Token guardado" : "Sin token");
  pintarPendientes(r.pendientes);
  const enCurso = r.jobs.filter(j => j.estado === "running" || j.estado === "queued").length;
  $("#rd-resumen").textContent = (enCurso ? `· ${enCurso} activas/en cola` : "") + (r.velocidad ? ` · ${r.velocidad}` : "")
    + (r.identificando ? ` · identificando ${r.identificando}…` : "");
  const clave = JSON.stringify(r.jobs) + [...rdColaMarcados].join();
  if (clave === ultimaColaRD) return;
  ultimaColaRD = clave;
  $("#rd-cola").innerHTML = r.jobs.map(j => `
    <li data-id="${esc(j.id)}">
      <input type="checkbox" ${rdColaMarcados.has(j.id) ? "checked" : ""}>
      <span class="chip ${esc(j.estado)}">${esc(j.estado_texto)}</span>
      <span class="que">${esc(j.nombre)}
        <span class="sub">${esc(j.mensaje)}${j.tamano ? " · " + esc(j.bajado || "0") + " de " + esc(j.tamano) : ""}${j.velocidad ? " · " + esc(j.velocidad) : ""}</span>
        <span class="sub">${esc(j.destino)}</span>
        ${j.estado === "running" || j.estado === "paused" ? `<div class="mini"><div style="width:${j.progreso}%"></div></div>` : ""}
      </span>
    </li>`).join("") || '<li class="sub">No hay descargas.</li>';
}
$("#rd-cola").addEventListener("change", e => {
  const li = e.target.closest("li[data-id]");
  if (!li) return;
  e.target.checked ? rdColaMarcados.add(li.dataset.id) : rdColaMarcados.delete(li.dataset.id);
});
$$("[data-rd]").forEach(b => b.addEventListener("click", () => {
  const a = b.dataset.rd;
  if (a !== "limpiar" && !rdColaMarcados.size) { aviso("Marca primero alguna descarga de la lista."); return; }
  accion("/api/rd/cola/" + a, { ids: [...rdColaMarcados] });
  if (a === "quitar") rdColaMarcados.clear();
}));

// ------------------------------------------------------------------ Historial
let historialDatos = [];
async function cargarHistorial() {
  try {
    historialDatos = await api("/api/historial");
    const tipos = [...new Set(historialDatos.map(h => h.tipo))].sort();
    const actual = $("#hi-tipo").value;
    $("#hi-tipo").innerHTML = '<option value="">Todo</option>' + tipos.map(t => `<option>${esc(t)}</option>`).join("");
    $("#hi-tipo").value = tipos.includes(actual) ? actual : "";
    pintarHistorial();
  } catch (e) { aviso(e.message); }
}
function pintarHistorial() {
  const tipo = $("#hi-tipo").value;
  const q = $("#hi-buscar").value.trim().toLowerCase();
  const filas = historialDatos.filter(h => (!tipo || h.tipo === tipo) &&
    (!q || (h.que + " " + h.detalle).toLowerCase().includes(q)));
  const icono = { ok: "✔", error: "✖", cancelado: "⏹" };
  $("#hi-tabla tbody").innerHTML = filas.map(h => `
    <tr><td>${esc(h.fecha.replace("T", " ").slice(0, 16))}</td><td>${esc(h.tipo)}</td>
      <td><b>${esc(h.que)}</b><div class="sub">${esc(h.detalle)}</div></td>
      <td class="num"><span class="chip ${esc(h.resultado)}">${icono[h.resultado] || ""} ${esc(h.resultado)}</span></td></tr>`
  ).join("") || '<tr><td colspan="4" class="sub">Aún no hay nada en el historial.</td></tr>';
}
$("#hi-tipo").addEventListener("change", pintarHistorial);
$("#hi-buscar").addEventListener("input", pintarHistorial);
$("#hi-recargar").addEventListener("click", cargarHistorial);
$("#hi-borrar").addEventListener("click", () => {
  if (confirm("¿Borrar todo el historial? (No se borra ningún archivo descargado.)"))
    accion("/api/historial/borrar", {}).then(cargarHistorial);
});

// ------------------------------------------------------------------ Actualización semanal
$("#mt-auto").addEventListener("change", () =>
  accion("/api/mantenimiento/ajustes", { auto_actualizar: $("#mt-auto").checked },
         $("#mt-auto").checked ? "Se actualizará solo cada semana" : "Actualización automática desactivada"));

// ------------------------------------------------------------------ Ajustes / info
async function cargarInfo() {
  try {
    const i = await api("/api/info");
    $("#info-carpetas").innerHTML = i.carpetas.map(c => `<li>${c.problema
      ? `<span class="mal">✖</span> ${esc(c.nombre)}: <code>${esc(c.ruta)}</code><br><span class="sub">${esc(c.problema)}</span>`
      : `<span class="bien">✔</span> ${esc(c.nombre)}: <code>${esc(c.ruta)}</code>`}</li>`).join("");
    const h = i.herramientas;
    const fila = (ok, texto) => `<li><span class="${ok ? "bien" : "mal"}">${ok ? "✔" : "✖"}</span> ${texto}</li>`;
    $("#info-herramientas").innerHTML = [
      fila(true, `Python ${esc(i.python)} · yt-dlp ${esc(i.yt_dlp)}`),
      fila(h.ffmpeg, "ffmpeg"),
      fila(h.deno || h.node, "Deno / Node (YouTube los necesita)"),
      fila(h.rsync, "rsync (copia espejo)"),
      fila(h.mkvpropedit, "mkvpropedit (metadatos de películas MKV de Real-Debrid)"),
    ].join("");
    const ye = (i.ytdlp_estado || {}).yt_dlp || {};
    $("#mt-ytdlp").textContent = "yt-dlp " + (ye.installed || i.yt_dlp || "?")
      + (ye.message ? " · " + ye.message : "");
    const ap = i.autoprueba || {};
    $("#mt-autoprueba").textContent = ap.detail
      ? ((ap.ok ? "✔ " : "✖ ") + ap.detail) : "";
    const u = i.mantenimiento.ultima_actualizacion;
    $("#mt-ultima").textContent = u ? "Última actualización: " + u.replace("T", " ") : "Aún no se ha actualizado desde el panel.";
  } catch (e) {
    aviso(e.message);
    $("#info-carpetas").innerHTML = `<li><span class="mal">✖</span> No se pudieron comprobar las carpetas.<br><span class="sub">${esc(e.message)}</span></li>`;
  }
}
$("#mt-recargar").addEventListener("click", cargarInfo);
$("#mt-actualizar").addEventListener("click", () => accion("/api/mantenimiento/actualizar", {}));

// ------------------------------------------------------------------ ventana para elegir
let preguntaAbierta = null;  // {trabajo, id}
let mElegidos = new Set();
let mItems = [];

function abrirPregunta(trabajo, p) {
  preguntaAbierta = { trabajo, id: p.id, tipo: p.tipo };
  mItems = p.items;
  $("#m-buscar").value = "";
  if (p.tipo === "videos" || p.tipo === "archivos") {
    $("#m-titulo").textContent = p.tipo === "archivos" ? p.titulo
      : (p.titulo ? `Elegir vídeos — ${p.titulo}` : "Elegir vídeos");
    $("#m-videos-cabecera").hidden = false;
    mElegidos = new Set(mItems.map(i => i.n));
  } else {
    $("#m-titulo").textContent = p.titulo;
    $("#m-videos-cabecera").hidden = true;
    mElegidos = new Set([0]);
  }
  pintarPregunta();
  $("#modal").hidden = false;
}

function visibles() {
  const q = $("#m-buscar").value.trim().toLowerCase();
  return q ? mItems.filter(i => (i.titulo || i.nombre).toLowerCase().includes(q)) : mItems;
}

function pintarPregunta() {
  const videos = preguntaAbierta.tipo !== "artista";
  $("#m-lista").innerHTML = visibles().map(i => videos
    ? `<label class="m-item"><input type="checkbox" data-n="${i.n}" ${mElegidos.has(i.n) ? "checked" : ""}>
         <span class="n">${i.n}</span><span class="t">${esc(i.titulo)}</span><span class="d">${esc(i.duracion)}</span></label>`
    : `<label class="m-item"><input type="radio" name="m-art" data-n="${i.n}" ${mElegidos.has(i.n) ? "checked" : ""}>
         <span class="t">${esc(i.nombre)}</span><span class="d">${i.seguidores ? i.seguidores.toLocaleString("es-ES") + " seguidores" : ""}</span></label>`
  ).join("");
  $("#m-cuenta").textContent = videos ? `${mElegidos.size} de ${mItems.length} marcados` : "";
  $("#m-aceptar").textContent = videos ? `Descargar (${mElegidos.size})` : "Aceptar";
  $("#m-aceptar").disabled = !mElegidos.size;
}

$("#m-lista").addEventListener("change", e => {
  const n = Number(e.target.dataset.n);
  if (preguntaAbierta.tipo !== "artista") { e.target.checked ? mElegidos.add(n) : mElegidos.delete(n); }
  else { mElegidos = new Set([n]); }
  pintarPregunta();
});
$("#m-buscar").addEventListener("input", pintarPregunta);
$("#m-marcar").addEventListener("click", () => { visibles().forEach(i => mElegidos.add(i.n)); pintarPregunta(); });
$("#m-desmarcar").addEventListener("click", () => { visibles().forEach(i => mElegidos.delete(i.n)); pintarPregunta(); });

async function contestar(respuesta) {
  const p = preguntaAbierta;
  $("#modal").hidden = true;
  preguntaAbierta = null;
  // el título para Plex hay que leerlo ANTES de vaciar el modal
  const override = p && p.override ? p.override() : "";
  $("#m-extra").innerHTML = "";
  if (!p) return;
  if (p.tipo === "archivos") {
    if (respuesta !== null) rdDescargarArchivos(p.tid, respuesta, override);
    return;
  }
  try { await api(`/api/${p.trabajo}/responder`, { id: p.id, respuesta }); } catch (e) { aviso(e.message); }
}
$("#m-cancelar").addEventListener("click", () => contestar(null));
$("#m-aceptar").addEventListener("click", () => {
  const lista = [...mElegidos].sort((a, b) => a - b);
  contestar(preguntaAbierta.tipo === "artista" ? lista[0] : lista);
});
document.addEventListener("keydown", e => { if (e.key === "Escape" && preguntaAbierta) contestar(null); });

// ------------------------------------------------------------------ estado (cada segundo)
const siguiente = { youtube: 0, spotify: 0, espejo: 0, mantenimiento: 0 };
let spotifyOcupado = false;
let refrescando = false;

function pintarTrabajo(nombre, e) {
  const caja = $(`.progreso-caja[data-trabajo="${nombre}"]`);
  const pre = $(".registro", caja);
  if (e.reinicio) pre.textContent = "";
  if (e.lineas.length) {
    const abajo = pre.scrollHeight - pre.scrollTop - pre.clientHeight < 40;
    pre.textContent += e.lineas.join("\n") + "\n";
    if (pre.textContent.length > 400000) pre.textContent = pre.textContent.slice(-300000);
    if (abajo) pre.scrollTop = pre.scrollHeight;
  }
  siguiente[nombre] = e.siguiente;
  $(".etiqueta", caja).textContent = e.etiqueta || "";
  if (e.estado) $(".estado", caja).textContent = e.estado;
  const barra = $(".barra", caja);
  const indeterminada = e.corriendo && e.progreso === null;
  barra.classList.toggle("indeterminada", indeterminada);
  $("div", barra).style.width = indeterminada ? "" : `${Math.max(0, Math.min(100, e.progreso || 0))}%`;
  $(`#pestanas button[data-p="${nombre}"]`).classList.toggle("ocupado", e.corriendo);

  if (e.pregunta && (!preguntaAbierta || preguntaAbierta.id !== e.pregunta.id)) abrirPregunta(nombre, e.pregunta);
  if (!e.pregunta && preguntaAbierta && preguntaAbierta.trabajo === nombre && preguntaAbierta.tipo !== "archivos") {
    $("#modal").hidden = true;  // contestada desde otro navegador, o cancelada
    preguntaAbierta = null;
  }
}

async function refrescar() {
  if (refrescando) return;
  refrescando = true;
  try {
    const q = new URLSearchParams(siguiente).toString();
    const est = await api("/api/estado?" + q);
    for (const nombre of Object.keys(siguiente)) pintarTrabajo(nombre, est[nombre]);
    pintarColaYouTube(est.cola_youtube || []);
    pintarRD(est.rd);

    $("#yt-cancelar").disabled = !est.youtube.corriendo;
    spotifyOcupado = est.spotify.corriendo;
    $("#sp-buscar").disabled = spotifyOcupado;
    $("#sp-cancelar").disabled = !spotifyOcupado;
    recibirAlbumes(est.spotify.resultado);
    if (!albumes.length) $("#sp-descargar").disabled = true;
    if (espejoOcupado !== est.espejo.corriendo) {
      espejoOcupado = est.espejo.corriendo;
      $$("#es-copias button[data-accion=simular], #es-copias button[data-accion=copiar]").forEach(b => { b.disabled = espejoOcupado; });
    }
    $("#es-cancelar").disabled = !est.espejo.corriendo;
    $("#mt-actualizar").disabled = est.mantenimiento.corriendo;
    const algo = Object.keys(siguiente).some(n => est[n].corriendo) || (est.rd && est.rd.activos > 0)
      || (est.cola_youtube || []).some(i => i.estado === "en cola" || i.estado === "descargando");
    document.title = algo ? "⏳ Panel de descargas" : "Panel de descargas";
    $('#pestanas button[data-p="realdebrid"]').classList.toggle("ocupado", !!(est.rd && est.rd.activos > 0));
    if ((est.cola_youtube || []).some(i => i.estado === "en cola")) $('#pestanas button[data-p="youtube"]').classList.add("ocupado");
  } catch (e) {
    // El panel puede estar reiniciándose tras una actualización: se reintenta solo.
  } finally {
    refrescando = false;
  }
}

async function cargarFirma() {
  try {
    const f = await api("/api/firma");
    const banner = $("#banner-firma");
    if (f.signing_warning) {
      $("#banner-firma-texto").textContent = "⚠️ " + f.signing_warning;
      banner.hidden = false;
    } else {
      banner.hidden = true;
    }
  } catch (_) { /* sin aviso si no se puede comprobar */ }
}
cargarFirma();
setInterval(cargarFirma, 300000);
cargarAjustes().catch(e => aviso(e.message));
if (location.hash && $(location.hash + ".pagina")) abrirPestana(location.hash.slice(1));
refrescar();
setInterval(refrescar, 1000);
