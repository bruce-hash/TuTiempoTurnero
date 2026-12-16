import { chargeAt, money, mpPctOf, mustPayTotal, payNow, pctTxt } from "../../lib/dinero.js";
import { termName } from "../../lib/cobro.js";
import { esc } from "../../lib/dom.js";
import { dayLabel, toMin } from "../../lib/fechas.js";
import { pr } from "../../lib/prestadores.js";
import { RUBRO } from "../../lib/rubros.js";
import { PREP, selAdds, selDur, selPrice } from "../../lib/servicios.js";
import { intakeQuestions } from "../../lib/preguntas.js";
import { cfg, happyAt, priceAt, seriesDates, slotsFor, uname } from "../../lib/turnero.js";
import { conQuien, staffName } from "../../lib/equipo.js";
import { S } from "../../state.js";
import { myStamps, stampGoal } from "../../ui/sellos.js";
import { ic } from "../../ui/iconos.js";

// F3 (D71): sin cuenta, los datos del invitado (todos obligatorios: con el email le llegan la confirmación y el enlace)
function guestBox() {
  const data = S.guestData || {};
  const field = (id, label, attrs, value, hint) =>
    `<div class="f"><label for="${id}">${label}</label><input id="${id}" ${attrs} value="${esc(value || "")}">${hint ? `<span class="hint">${hint}</span>` : ""}</div>`;
  return `<div class="panel guestbox"><p class="lbl">Tus datos</p>
   <p class="note" style="text-align:left;margin:0 0 8px">Reservás sin cuenta. ¿Tenés una? <button type="button" class="lnk" data-act="guestLogin">Ingresá</button></p>
   ${field("gFirst", "Nombre", 'autocomplete="given-name" maxlength="40"', data.first)}${field("gLast", "Apellido", 'autocomplete="family-name" maxlength="40"', data.last)}
   ${field("gPhone", "Celular", 'type="tel" inputmode="tel" autocomplete="tel" maxlength="20" placeholder="2284 123456"', data.phone, "Lo ve solo el negocio, para avisarte si cambia algo.")}
   ${field("gEmail", "Email", 'type="email" inputmode="email" autocomplete="email" maxlength="254"', data.email, "Te mandamos la confirmación y el enlace para ver o cancelar tu reserva.")}
   <p class="note" style="text-align:left;margin:4px 0 0">Al reservar aceptás los <u class="lnk" role="link" tabindex="0" data-go="terminos" style="cursor:pointer">términos y condiciones</u> y la <u class="lnk" role="link" tabindex="0" data-go="privacidad" style="cursor:pointer">política de privacidad</u>.</p></div>`;
}

// 13/11: la seña siempre va con Mercado Pago (D06); «Efectivo» y «Mercado Pago» de abajo son para el resto, en el local.
// Antes decía «¿Cómo pagás el resto?» y «Efectivo» a secas: parecía que se podía pagar todo en efectivo.
// confirmación y pago de la reserva: repetición (serie de 3 turnos más), forma de pago (Mercado Pago, efectivo
// en el local para el resto, o premio de sellos) y el resumen. Los montos acá son para mostrar: el cobro real lo
// calcula la base al crear la reserva.
// E-19: las preguntas previas del rubro, todas opcionales; lo que se contesta lo ve el profesional en la ficha del turno
function intakeBox(prov, cat) {
  const qs = S.reprog ? [] : intakeQuestions(cat);
  if (!qs.length) {
    return "";
  }
  const answers = S.intake || {};
  return `<div class="panel intake"><p class="lbl">Antes del turno <span class="hint">(opcional)</span></p>
   <p class="note" style="text-align:left;margin:0 0 6px">Lo que contestes lo ve ${esc(prov.name)} en su agenda.</p>
   ${qs
     .map(([key, label, opts]) =>
       opts === "text"
         ? `<div class="f"><label for="iq_${key}">${esc(label)}</label><input id="iq_${key}" data-iq="${key}" maxlength="200" autocomplete="off" value="${esc(answers[key] || "")}"></div>`
         : `<div class="f"><p class="iql" id="iql_${key}">${esc(label)}</p><div class="seg3" role="group" aria-labelledby="iql_${key}">${opts
             .map((opt) => `<button type="button" data-iqk="${key}" data-iqv="${esc(opt)}" aria-pressed="${answers[key] === opt}">${esc(opt)}</button>`)
             .join("")}</div></div>`,
     )
     .join("")}</div>`;
}
// F1: con quién (la elegida en «¿Con quién?», o «Cualquiera»: la base elige y se ve en Mis turnos)
function withWhom(prov, svc) {
  const who = conQuien(prov, svc);
  if (who === undefined) {
    return "";
  }
  return `<div class="hint conq-co">${ic("perfil")} ${typeof who == "number" ? `Con ${esc(staffName(prov.id, who))}` : "Con quien esté libre (lo ves en Mis turnos)"}</div>`;
}
export function vCheckoutTurno() {
  const prov = pr(S.pid);
  const svc = prov && prov.svcs[S.svc];
  if (!prov || !svc) {
    return '<div class="narrow" style="margin-top:24px"><div class="panel" style="text-align:center"><b>Ese servicio ya no está disponible.</b><button class="btn btn-pri btn-block" style="margin-top:12px" data-go="home">Volver</button></div></div>';
  }
  const conf = cfg(prov.id);
  // F3 (D71): sin cuenta, sin sellos ni series
  const guest = !!S.guest && !S.user;
  if (guest) {
    S.rep = 0;
  }
  const goal = svc && !guest ? stampGoal(prov.id, svc) : 0;
  const canRedeem = !!goal && !S.reprog && !!(myStamps(prov.id, svc) >= goal);
  // D22: si el prestador no puede cobrar señas, el único turno posible es el canje del premio
  const rewardOnly = prov.canCharge === false;
  if (rewardOnly && canRedeem) {
    S.payM = "reward";
  }
  if (S.payM === "reward" && !canRedeem) {
    S.payM = "mp";
  }
  if (rewardOnly && !canRedeem) {
    return `<div class="narrow" style="margin-top:24px"><div class="panel" style="text-align:center"><b>Este profesional todavía no toma turnos online.</b><p class="note">Solo podés canjear tu premio de sellos, en el servicio de la tarjeta llena.</p><button class="btn btn-pri btn-block" style="margin-top:12px" data-go="perfil" data-id="${prov.id}">Volver al perfil</button></div></div>`;
  }
  if (S.payM === "reward") {
    S.rep = 0;
  }
  if (!S.slot) {
    return `<div class="narrow" style="margin-top:24px"><div class="panel" style="text-align:center"><b>Elegí un horario primero.</b><button class="btn btn-pri btn-block" style="margin-top:12px" data-go="perfil" data-id="${prov.id}">Elegir horario</button></div></div>`;
  }
  const base = selPrice(prov);
  const dur = selDur(prov);
  const adds = selAdds(prov);
  const cat = svc[3];
  const rubro = RUBRO[cat] || RUBRO.b;
  const user = uname();
  const price = priceAt(prov.id, base, S.slot.date, S.slot.time);
  const happy = happyAt(prov.id, S.slot.date, toMin(S.slot.time));
  const mustTotal = mustPayTotal(prov.id, user);
  const deposit = payNow(prov.id, price, user);
  const rep = S.rep || 0;
  // los próximos 3 turnos de la serie: los ocupados se saltean
  const series = (rep ? seriesDates(S.slot.date, rep, 3) : []).map((date) => {
    const free = slotsFor(prov.id, date, dur, null, true, false, conQuien(prov)).list.some((slot) => slot.free && slot.time === S.slot.time);
    const seriesPrice = priceAt(prov.id, base, date, S.slot.time);
    return {
      k: date,
      ok: free,
      price: seriesPrice,
      now: payNow(prov.id, seriesPrice, user),
    };
  });
  const seriesOk = series.filter((item) => item.ok);
  const depositTotal = deposit + seriesOk.reduce((sum, item) => sum + item.now, 0);
  const priceTotal = price + seriesOk.reduce((sum, item) => sum + item.price, 0);
  const count = 1 + seriesOk.length;
  // D34: por cada turno, comisión de TuTiempo (% de su precio) y costo de Mercado Pago del plazo del prestador (la base hace
  // la misma cuenta al reservar)
  const charges = [[deposit, price]].concat(seriesOk.map((item) => [item.now, item.price])).map(([amount, itemPrice]) => chargeAt(prov.id, amount, itemPrice));
  const feeTotal = charges.reduce((sum, item) => sum + item.fee, 0);
  const mpTotal = charges.reduce((sum, item) => sum + item.mp, 0);
  const mpPct = mpPctOf(prov.id);
  // forma de pago (principal) y resumen con el botón de pagar (lateral, en la compu fijo al bajar)
  const [payMain, paySide] = (() => {
     const cashOk = conf.cash !== false && !mustTotal;
     const method = S.payM === "reward" && canRedeem ? "reward" : cashOk && S.payM === "cash" ? "cash" : "mp";
     const payNowTotal = method === "reward" ? 0 : depositTotal + feeTotal + mpTotal;
     // C52: lo que el cliente ve que va a pagar; antes de cobrar se compara con los precios recién pedidos
     S.payShown = payNowTotal;
     const rest = priceTotal - depositTotal;
     if (method === "reward") {
       return [`<div class="panel"><p class="lbl">¿Cómo pagás?</p><div class="paypick" role="radiogroup">
      <button type="button" role="radio" class="payopt" data-paym="reward" aria-checked="true"><span class="mp reward">${ic("premio")}</span><span><b>Usar mi premio</b><small class="hint">Canjeás ${goal} sellos de tu tarjeta de ${esc(svc[0])}: este turno es gratis.</small></span></button>
      ${rewardOnly ? "" : `<button type="button" role="radio" class="payopt" data-paym="mp" aria-checked="false"><span class="mp">MP</span><span><b>Mercado Pago</b><small class="hint">Pagar y guardar los sellos para después.</small></span></button>`}</div></div>
`, `<div class="panel"><div class="sum"><div><span>${esc(svc[0])}</span><span><s>${money(svc[2])}</s></span></div><div style="color:var(--ok)"><span>${ic("premio")} Premio de la tarjeta de sellos</span><span>−${money(svc[2])}</span></div>
      <div class="tot"><span>Pagás</span><span>${money(0)}</span></div></div></div>
     <p class="note" style="text-align:left;margin:0">Si cancelás, los sellos vuelven a tu tarjeta.</p>
     <div class="err" id="terr"></div><button class="btn btn-pri btn-block" type="submit">Canjear premio y reservar</button>`];
     } else {
       return [`<div class="panel"><p class="lbl">${rest > 0 ? "Ahora: la seña, con Mercado Pago" : "Ahora, con Mercado Pago"}</p>
      <div class="paym"><span class="mp">MP</span><span><b>${rest > 0 ? `Seña de ${money(depositTotal)}` : money(depositTotal)}${feeTotal + mpTotal ? ` + ${money(feeTotal + mpTotal)} de ${mpTotal ? "comisiones" : "comisión"}` : ""} con Mercado Pago</b><small class="hint">${rest > 0 ? "Es obligatoria: con la seña pagada tu turno queda confirmado." : "Este profesional cobra el total al reservar."}</small></span></div>
      ${canRedeem ? `<div class="paypick" style="margin-top:10px"><button type="button" role="radio" class="payopt" data-paym="reward" aria-checked="false"><span class="mp reward">${ic("premio")}</span><span><b>Usar mi premio</b><small class="hint">Tu tarjeta de ${esc(svc[0])} está llena: este turno gratis, sin seña.</small></span></button></div>` : ""}
      ${mustTotal ? '<p class="alert" style="margin-top:10px">Este profesional pide pagar el total por faltas anteriores sin aviso.</p>' : ""}</div>
    ${
      rest > 0
        ? `<div class="panel"><p class="lbl">Después, en el local: ¿cómo pagás los ${money(rest)} que faltan?</p><div class="paypick" role="radiogroup">
      ${cashOk ? `<button type="button" role="radio" class="payopt" data-paym="cash" aria-checked="${method === "cash"}"><span class="mp cash">$</span><span><b>Efectivo en el local</b><small class="hint">El día del turno. La seña igual se paga ahora con Mercado Pago.</small></span></button>` : ""}
      <button type="button" role="radio" class="payopt" data-paym="mp" aria-checked="${method === "mp"}"><span class="mp">MP</span><span><b>Mercado Pago en el local</b><small class="hint">El día del turno, con QR o transferencia.</small></span></button></div></div>`
        : ""
    }
`, `<div class="panel"><div class="sum">
     <div><span>${esc(svc[0])}</span><span>${money(svc[2])}</span></div>
     ${happy ? `<div style="color:var(--ok)"><span>Happy hour −${happy}%</span><span>−${money(base - price)}</span></div>` : ""}
     ${seriesOk.length ? `<div><span>${seriesOk.length} turno${seriesOk.length > 1 ? "s" : ""} más</span><span>${money(priceTotal - price)}</span></div>` : ""}
     <div class="sumsep"><span>${rest > 0 ? "Seña" : "Pago"} para ${esc(prov.name)}${
       count > 1
         ? ` (${(() => {
             const amounts = [deposit].concat(seriesOk.map((item) => item.now));
             if (amounts.every((amount) => amount === amounts[0])) {
               return money(amounts[0]) + " × " + count;
             } else {
               return amounts.map(money).join(" + ");
             }
           })()})`
         : ""
     }</span><span>${money(depositTotal)}</span></div>
     <div class="feerow"><span>Comisión TuTiempo (${pctTxt()}% del servicio)</span><span>${money(feeTotal)}</span></div>
     ${mpTotal ? `<div class="feerow"><span>Costo de Mercado Pago (acreditación ${!conf.term || conf.term === "instant" ? "al instante" : "en " + termName(conf.term)}, ${pctTxt(mpPct)}% del total)</span><span>${money(mpTotal)}</span></div>` : ""}
     <div class="tot"><span>Pagás ahora</span><span>${money(payNowTotal)}</span></div>
     ${rest > 0 ? `<div class="feeline"><span>Después, en el local${count > 1 ? ` (los ${count} turnos)` : ""} · ${method === "cash" ? "efectivo" : "Mercado Pago"}</span><span>${money(rest)}</span></div>` : ""}</div>
     <p class="note" style="text-align:left;margin:6px 0 0">${rest > 0 ? `La seña es para ${esc(prov.name)} y se descuenta del precio. ` : ""}${mpTotal ? "Se suma la comisión de TuTiempo y el costo de Mercado Pago por la acreditación" : "La comisión de TuTiempo se paga aparte"}, al reservar${count > 1 ? `: por cada uno de los ${count} turnos` : ""}.</p></div>
    <p class="note" style="text-align:left;margin:0">Si no vas, no se devuelve lo pagado. Si cancela el profesional, te devolvemos todo lo que pagaste.</p>
    <div class="err" id="terr"></div>
    <button class="btn btn-pri btn-block" type="submit">Pagar ${money(payNowTotal)} y reservar${count > 1 ? ` ${count} turnos` : ""}</button>`];
     }
   })();
  return `<button class="back" data-go="perfil" data-id="${prov.id}">← Cambiar horario</button>
  <form class="narrow stack cols2 co" id="fTurno" novalidate>
   <div class="co-main">
   <h1 class="h1">Confirmá tu turno</h1>
   <div class="panel turnocard"><div class="tdate"><span>${esc(dayLabel(S.slot.date, true))}</span><b>${S.slot.time}</b></div>
    <div><b>${esc(svc[0])}</b>${adds.length ? `<div class="hint">+ ${adds.map((addon) => esc(addon[0])).join(" · ")}</div>` : ""}<div class="hint">${dur} min · ${esc(prov.name)}</div>${withWhom(prov, svc)}<div class="hint">${ic("ubicacion")} ${esc(prov.addr)}</div></div></div>
   ${PREP(prov, svc) ? `<div class="panel prepbox"><b>Antes de venir</b><p>${esc(PREP(prov, svc))}</p></div>` : ""}
   ${intakeBox(prov, cat)}
   ${guest ? guestBox() : ""}
   ${
     S.payM === "reward" || guest || rubro.reps.length < 2
       ? ""
       : `<div class="panel"><p class="lbl">¿Lo hacés seguido?</p>
     <div class="seg3" role="group" aria-label="Repetir turno">${rubro.reps
       .map((weeks) => [weeks, weeks === 0 ? "Una vez" : weeks === 1 ? "Cada semana" : `Cada ${weeks} sem.`])
       .map(([weeks, label]) => `<button type="button" data-rep="${weeks}" aria-pressed="${rep === weeks}">${label}</button>`)
       .join("")}</div>
     ${
       rep
         ? `<p class="note" style="text-align:left;margin:10px 0 8px">Reservamos también los próximos 3 turnos, mismo día y hora.</p>
       <ul class="ag">${series.map((item) => `<li><span class="ag-t">${esc(dayLabel(item.k))}</span><div><b>${S.slot.time} h</b><span>${item.ok ? money(item.price) : "Ocupado, se saltea"}</span></div>${item.ok ? '<span class="chip ok">✓ Libre</span>' : '<span class="chip bad">✕ Ocupado</span>'}</li>`).join("")}</ul>`
         : ""
     }</div>`
   }
   ${payMain}
   </div>
   <div class="co-side">${paySide}</div>
  </form>`;
}
