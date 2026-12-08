import { LIVE } from "../../config.js";
import { MP_TERMS, chargeFor } from "../../lib/cobro.js";
import { money, pctTxt } from "../../lib/dinero.js";
import { esc } from "../../lib/dom.js";
import { HOLIDAY_KINDS, holidayLabel, kindName } from "../../lib/feriados.js";
import { isoToLocal } from "../../lib/fechas.js";
import { dniRequired } from "../../lib/verificacion.js";
import { S } from "../../state.js";
import { store } from "../../store.js";
import { stampsOn } from "../../ui/sellos.js";
import { DEPOSIT_PCT } from "../../lib/sena.js";
import { ic } from "../../ui/iconos.js";

// D34: comisión de TuTiempo (% del precio del servicio) y % de Mercado Pago por plazo de acreditación. El ejemplo, con un
// corte de $20.000, la seña fija (D06, 30%) y los valores guardados (comisión y Mercado Pago al instante), es solo para
// mostrar: la base hace la misma cuenta al reservar (charge_parts).
const MP_REF = { instant: 7.61, d10: 5.31, d18: 4.1, d35: 1.8 };
export function admCom(data) {
  const fees = store.FEES;
  const pct = fees.commission;
  const price = 2e4;
  const ex = chargeFor(Math.round((price * DEPOSIT_PCT) / 100), pct, fees.mp.instant, price);
  const rows = MP_TERMS.map(([term, name]) => `<tr><td>${name}</td><td><div class="comrow"><input id="admMp-${term}" type="text" inputmode="decimal" maxlength="5" value="${pctTxt(fees.mp[term])}" aria-label="Mercado Pago, ${name}, en porcentaje" autocomplete="off"><span class="pctl">%</span></div></td><td class="hint">${pctTxt(MP_REF[term])}%</td></tr>`).join("");
  return `<form class="panel" id="fCom" novalidate><p class="lbl">Comisión de TuTiempo</p>
    <div class="comrow"><input id="admCom" type="text" inputmode="decimal" maxlength="5" value="${pctTxt(pct)}" aria-label="Comisión en porcentaje del precio del turno" autocomplete="off"><span class="pctl">% del servicio</span></div>
    <p class="note" style="text-align:left;margin:8px 0 10px">Entre 0 y 30, con decimales si querés (por ejemplo 7 u 8,5). Es un % del <b>precio del turno</b> (con descuentos y adicionales), se cobra al reservar junto con la seña y la paga el cliente aparte: el profesional recibe su seña completa.</p>
    <p class="lbl" style="margin-top:14px">Comisión de Mercado Pago por plazo de acreditación</p>
    <table class="mptab"><thead><tr><th>Plazo</th><th>% que se suma</th><th>Referencia (con IVA)</th></tr></thead><tbody>${rows}</tbody></table>
    <p class="note" style="text-align:left;margin:8px 0 10px">De 0 a 15. Cada profesional elige su plazo en Horarios (el mismo que en su cuenta de Mercado Pago). Con 0, al cliente no se le suma nada y el costo de Mercado Pago lo absorbe el profesional, como hasta ahora. Las referencias cambian según la provincia y Mercado Pago las actualiza.</p>
    <div class="panel comex"><p class="lbl" style="margin:0 0 6px">Ejemplo: corte de ${money(price)}, seña del ${DEPOSIT_PCT}%, acreditación al instante</p><div class="sum">
      <div><span>Seña para el profesional</span><span>${money(ex.deposit)}</span></div>
      <div><span>Comisión TuTiempo (${pctTxt(pct)}% del servicio)</span><span>${money(ex.fee)}</span></div>
      <div><span>Costo de Mercado Pago (${pctTxt(fees.mp.instant)}% del total)</span><span>${money(ex.mp)}</span></div>
      <div class="tot"><span>El cliente paga al reservar</span><span>${money(ex.total)}</span></div></div>
      <p class="note" style="text-align:left;margin:6px 0 0">Total = (seña + comisión) / (1 − % de Mercado Pago), redondeado para arriba. El profesional recibe ${money(ex.deposit)} ahora y ${money(price - ex.deposit)} en el local; TuTiempo, ${money(ex.fee)}.</p></div>
    <p class="note" style="text-align:left;margin:0 0 10px">Los cambios valen para las reservas nuevas; las ya hechas no cambian.</p>
    <div class="err" id="comerr"></div><button class="btn btn-pri btn-block" type="submit">Guardar comisiones</button></form>${dniPanel()}${newHoldsPanel()}${stampsPanel()}${secondaryPanel()}${guestsPanel()}${holidaysPanel()}${LIVE ? siteForm(data.siteUrl) : ""}`;
}
// H24: dirección del sitio con la que la base arma los links de los avisos a los clientes (recordatorios, cancelaciones)
function siteForm(url) {
  return `<form class="panel" id="fSite" novalidate><p class="lbl">Dirección del sitio</p>
    <input id="admSite" type="url" inputmode="url" maxlength="100" value="${esc(url || "")}" placeholder="https://tutiempo.com.ar" aria-label="Dirección del sitio" autocomplete="off">
    <p class="note" style="text-align:left;margin:8px 0 10px">La que abren los clientes: <b>https://</b> y el dominio, sin barra al final ni nada después. Con ella se arman los links de los avisos (por ejemplo <i>${esc(url || "https://tutiempo.com.ar")}/nombre-del-negocio</i>). En el entorno de prueba, la del subdominio de prueba.</p>
    <div class="err" id="siteerr"></div><button class="btn btn-pri btn-block" type="submit">Guardar dirección</button></form>`;
}
// Bloque D (D26): "Exigir DNI para aprobar prestadores" (hoy activada). Apagada, se aprueba sin DNI y nadie gana el sello
// "Identidad verificada" sin haberse verificado.
// C29 (V5 resto): "Tarjetas de sellos" para toda la plataforma. Apagadas, no se ven en ningún lado y no se suman sellos;
// los datos quedan y al encenderlas vuelven como estaban (los premios ganados se canjean al reactivar).
function stampsPanel() {
  const on = stampsOn();
  return `<div class="panel"><p class="lbl">Sellos</p><div class="swrow"><div><b>${ic("sellos")} Tarjetas de sellos</b><div class="hint">${on ? "Los profesionales pueden dar sellos y los clientes canjean su premio" : "Apagadas: no se ven en ningún lado y no se suman sellos"}</div></div><button class="tg" data-act="admStamps" aria-pressed="${on}" aria-label="Tarjetas de sellos"></button></div>
    <p class="note" style="text-align:left;margin:8px 0 0">${on ? "Si las apagás, desaparecen de los perfiles, de Mis turnos y del panel de los profesionales, y no se suman sellos. Las tarjetas, los sellos y los premios ganados quedan guardados." : "Si las volvés a encender, cada cliente vuelve a ver su tarjeta como estaba y los premios ganados se pueden canjear."}</p></div>`;
}
// 3d (D58): las cuentas de Mercado Pago de los integrantes de un equipo. Apagadas hasta el cobro real de prueba: todas las
// señas van a la cuenta de la dueña. Prendidas, cada integrante puede conectar la suya y la dueña la confirma.
function secondaryPanel() {
  const on = S.secondaryOn === true;
  return `<div class="panel"><p class="lbl">Equipos</p><div class="swrow"><div><b>${ic("mp")} Mercado Pago de cada integrante</b><div class="hint">${on ? "Cada integrante puede cobrar las señas de sus turnos en su cuenta, cuando la dueña la confirma" : "Apagado: todas las señas se cobran en la cuenta de la dueña del negocio"}</div></div><button class="tg" data-act="admSecondary" aria-pressed="${on}" aria-label="Mercado Pago de cada integrante"></button></div>
    <p class="note" style="text-align:left;margin:8px 0 0">${on ? "Si lo apagás, los turnos nuevos se cobran en la cuenta de la dueña. Lo que ya se cobró en la cuenta de un integrante queda ahí (las devoluciones salen de esa cuenta)." : "Prendelo recién después del cobro real de prueba con una cuenta de integrante."}</p></div>`;
}
// F3 (D51, D71): reservas sin cuenta para toda la plataforma (apagadas por defecto). Prendidas, quien no tiene cuenta
// reserva con nombre, celular y email pagando la seña; cada negocio las puede apagar para sí.
function guestsPanel() {
  const on = S.guestsOn === true;
  return `<div class="panel"><p class="lbl">Reservas</p><div class="swrow"><div><b>${ic("misturnos")} Reservas sin cuenta</b><div class="hint">${on ? "Se puede reservar con nombre, celular y email, pagando la seña" : "Apagadas: para reservar hay que tener cuenta"}</div></div><button class="tg" data-act="admGuests" aria-pressed="${on}" aria-label="Reservas sin cuenta"></button></div>
    <p class="note" style="text-align:left;margin:8px 0 0">${on ? "Si las apagás, nadie más reserva sin cuenta; quien ya reservó sigue entrando con su enlace. Cada negocio también las puede apagar para sí, en su Perfil." : "Con la seña obligatoria y topes por email, celular y negocio. Cada negocio las puede apagar para sí."}</p></div>`;
}
// D62 (S04): nadie acapara los horarios de un negocio con cuentas recién creadas. Con el tope lleno, la cuenta nueva ve
// lo mismo que un horario ocupado; la base lo hace cumplir (bookings_new_account_holds).
function newHoldsPanel() {
  const cfg = S.newHolds || { max: 3, days: 7 };
  return `<form class="panel" id="fNewHolds" novalidate><p class="lbl">Reservas sin pagar de cuentas nuevas</p>
    <div class="opts" style="grid-template-columns:repeat(2,minmax(0,1fr))"><div class="f"><label for="nhMax">Por negocio, a la vez</label><input id="nhMax" type="number" inputmode="numeric" min="1" max="50" value="${+cfg.max}"></div>
    <div class="f"><label for="nhDays">Cuenta nueva: menos de (días)</label><input id="nhDays" type="number" inputmode="numeric" min="0" max="90" value="${+cfg.days}"></div></div>
    <p class="note" style="text-align:left;margin:8px 0 10px">${+cfg.days ? `Un negocio no puede tener más de <b>${+cfg.max}</b> reserva${+cfg.max > 1 ? "s" : ""} esperando el pago de la seña hechas por cuentas creadas hace menos de <b>${+cfg.days}</b> día${+cfg.days > 1 ? "s" : ""}. Con el tope lleno, la cuenta nueva ve el horario como ocupado. Una serie cuenta como una sola reserva.` : "Con 0 días no hay tope: cualquier cuenta reserva sin límite por negocio (siguen los topes por cuenta)."} El horario se retiene 10 minutos mientras se paga.</p>
    <div class="err" id="nherr"></div><button class="btn btn-ghost btn-block" type="submit">Guardar</button></form>`;
}
function dniPanel() {
  const on = dniRequired();
  return `<div class="panel"><p class="lbl">Verificación</p><div class="swrow"><div><b>${ic("dni")} Exigir DNI para aprobar profesionales</b><div class="hint">${on ? "Para aprobar a un profesional hacen falta su número de DNI y las fotos del frente y del dorso" : "Los profesionales nuevos se aprueban sin DNI"}</div></div><button class="tg" data-act="admReqDni" aria-pressed="${on}" aria-label="Exigir DNI para aprobar profesionales"></button></div>
    <p class="note" style="text-align:left;margin:8px 0 0">${on ? "Si la apagás, el alta y el panel dejan de pedir el DNI y aprobás a los profesionales nuevos solo con sus datos." : "Si la volvés a activar, los profesionales pendientes tienen que cargar su DNI antes de que los apruebes."} Los que ya tienen el DNI verificado siguen mostrando “Identidad verificada”.</p></div>`;
}
// 7/11 · Feriados (D39): la lista oficial del año en curso y del siguiente, que trae el servidor de la fuente pública
// (holidays-sync, los lunes). El admin la revisa, la corrige si hace falta y la confirma una vez por año: desde ahí esos
// días quedan cerrados para todos los profesionales (10/11), que los abren desde Horarios; el aviso llega 7 días antes.
function holidaysPanel() {
  const years = S.admHol || [];
  const when = (iso) => (iso ? isoToLocal(iso).date.split("-").reverse().slice(0, 2).join("/") : "");
  const yearBox = (y) => {
    const status = y.confirmed_at
      ? `<span class="chip ok">✓ Confirmado el ${esc(when(y.confirmed_at))}</span>`
      : '<span class="chip gray">Sin confirmar: los profesionales todavía no lo ven</span>';
    const source = y.fetch_error
      ? `<p class="hint holerr">${ic("aviso")} La fuente falló${y.fetched_at ? ` (${esc(when(y.fetched_at))})` : ""}: ${esc(y.fetch_error)}. Si no se arregla, cargá o corregí los feriados a mano.</p>`
      : y.fetched_at
        ? `<p class="hint">Traídos ${y.fetched_from === "google" ? "del calendario de Google (respaldo: ArgentinaDatos no respondió; revisá los tipos)" : "de ArgentinaDatos"} el ${esc(when(y.fetched_at))}: ${+y.fetched_count || 0}.</p>`
        : '<p class="hint">Todavía no se trajeron de la fuente.</p>';
    const changed = y.source_changed ? `<p class="hint holerr">${ic("aviso")} La fuente cambió después de confirmar (por ejemplo, un traslado por decreto). Revisá la lista, corregí lo que haga falta y volvé a confirmar.</p>` : "";
    const days = (y.days || [])
      .map((h) => `<li data-hday="${esc(h.day)}"><span class="ag-t">${esc(h.day.slice(8, 10))}/${esc(h.day.slice(5, 7))}</span><div><b>${esc(h.name)}</b><span>${esc(holidayLabel(h.day))} · ${esc(kindName(h.kind))}${h.source === "admin" ? " · cargado a mano" : ""}</span></div><button type="button" class="xbtn" data-act="admHolDel" data-d="${esc(h.day)}" aria-label="Borrar ${esc(h.name)}">${ic("borrar")}</button></li>`)
      .join("");
    return `<div class="holyear"><div class="holyear-h"><b>${y.year}</b>${status}</div>${source}${changed}
     ${days ? `<ul class="ag holadm">${days}</ul>` : '<p class="note" style="text-align:left">No hay feriados cargados.</p>'}
     ${(!y.confirmed_at || y.source_changed) && (y.days || []).length ? `<button type="button" class="btn btn-pri btn-block" data-act="admHolConfirm" data-y="${y.year}">Confirmar los feriados de ${y.year}</button>` : ""}</div>`;
  };
  return `<div class="panel holpanel-adm"><p class="lbl">${ic("agenda")} Feriados</p>
   <p class="note" style="text-align:left;margin:0 0 10px">Los nacionales (inamovibles y trasladables) y los días no laborables con fines turísticos; no los provinciales ni los municipales. La lista oficial la trae el servidor todos los lunes de ArgentinaDatos y, si no responde, del calendario público de feriados de Google. Revisala y confirmala una vez por año: desde ahí esos días quedan cerrados para todos los profesionales (los turnos que ya tenían se mantienen y les avisamos). El que trabaja lo abre desde Horarios; el aviso le llega 7 días antes. Si corregís la lista después, vale para los días que todavía no pasaron.</p>
   ${years.map(yearBox).join("")}
   <form id="fHol" class="stack" style="gap:8px;margin-top:12px" novalidate><p class="lbl" style="margin:0">Agregar o corregir un feriado</p>
    <div class="opts" style="grid-template-columns:repeat(2,minmax(0,1fr))"><div class="f"><label for="holD">Fecha</label><input id="holD" type="date"></div>
    <div class="f"><label for="holK">Tipo</label><select id="holK">${HOLIDAY_KINDS.map(([id, name]) => `<option value="${id}">${name}</option>`).join("")}</select></div></div>
    <div class="f"><label for="holN">Nombre</label><input id="holN" maxlength="80" autocomplete="off" placeholder="Día de la Soberanía Nacional"></div>
    <p class="hint" id="holerr" role="alert"></p>
    <button class="btn btn-ghost btn-block" type="submit">Guardar feriado</button></form>
   ${LIVE ? '<button type="button" class="btn btn-ghost btn-block" style="margin-top:8px" data-act="admHolFetch">Traer de nuevo de la fuente</button>' : ""}</div>`;
}
