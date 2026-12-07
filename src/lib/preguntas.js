// Preguntas previas al turno (E-19): las de cada rubro (RUBRO[cat].q: [clave, pregunta, opciones | "text"]). El cliente
// las contesta en la confirmación (todas opcionales), viajan como p_intake a book_slot (la base las limpia y guarda en
// bookings.intake) y el profesional las ve en la ficha del turno de la Agenda.
import { RUBRO } from "./rubros.js";

export const intakeQuestions = (cat) => ((RUBRO[cat] || {}).q || []).filter((row) => Array.isArray(row) && row.length >= 3);

// solo las preguntas del rubro, texto de hasta 200 letras y, si la pregunta tiene opciones, una de ellas
export function cleanIntake(cat, answers) {
  const out = {};
  for (const [key, , opts] of intakeQuestions(cat)) {
    const value = answers && typeof answers[key] === "string" ? answers[key].trim().slice(0, 200) : "";
    if (value && (opts === "text" || (Array.isArray(opts) && opts.includes(value)))) {
      out[key] = value;
    }
  }
  return out;
}

// lo que ve el profesional: [pregunta, respuesta], en el orden del rubro y después lo que no reconozca (con su clave)
export function intakeRows(cat, answers) {
  if (!answers || typeof answers !== "object") {
    return [];
  }
  const qs = intakeQuestions(cat);
  const rows = qs.filter(([key]) => answers[key] != null && String(answers[key]).trim()).map(([key, label]) => [label, String(answers[key])]);
  const known = new Set(qs.map(([key]) => key));
  Object.keys(answers)
    .filter((key) => !known.has(key) && answers[key] != null && String(answers[key]).trim())
    .forEach((key) => rows.push([key, String(answers[key])]));
  return rows;
}

// avisos para el profesional según las respuestas (prueba de alergia, embarazo, sol antes del láser…)
export function intakeAlerts(cat, answers) {
  const alerts = [];
  if (answers) {
    if (cat === "l" && answers.primera === "Sí") {
      alerts.push("Primera vez: hacé la prueba de alergia al adhesivo");
    }
    if (cat === "m" && answers.embarazo === "Sí") {
      alerts.push("Embarazada: adaptá posición y técnica");
    }
    if (cat === "d" && answers.sol === "Sí") {
      alerts.push("Tomó sol hace poco: no hacer láser");
    }
    if (cat === "d" && answers.medica && answers.medica !== "No") {
      alerts.push("Revisar medicación antes del láser");
    }
    if (cat === "p" && answers.alergia === "Sí") {
      alerts.push("Alergia a tintes: hacer prueba de mechón 48 h antes");
    }
    if (cat === "l" && answers.sensible === "Sí") {
      alerts.push("Ojos sensibles: usar adhesivo para piel sensible");
    }
  }
  return alerts;
}
