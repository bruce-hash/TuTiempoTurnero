// AUD M-1: el aviso mínimo con la misma cuenta que la base (book_slot rechaza un comienzo anterior a now() + notice_min
// y next_free_slot pide s >= ahora + aviso): un horario se ofrece si empieza a `notice` minutos de `now` o más, sea el
// día que sea (un aviso de 24 h también corta los horarios de mañana). `now` es el NOW() de la app (hora de Argentina).
// Sin imports, para las pruebas de unidad.
export const noticeOk = (date, hm, notice, now) => new Date(date + "T" + hm + ":00") - now >= (notice || 0) * 6e4;
