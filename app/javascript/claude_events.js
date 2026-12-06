// Gli eventi di un lavoro di Claude in background (ClaudeTask sul server), letti a piccoli passi:
// una richiesta breve ogni secondo con «da=N», che restituisce { events, next, finished }.
// Così nessuna richiesta resta aperta per minuti e l'app resta libera; se la pagina si chiude, Claude continua.
// onEvent riceve ogni evento in ordine, onBatch (facoltativo) ogni risposta intera (per esempio per started_at);
// la promessa si risolve quando il lavoro è finito.
export async function followEvents(url, onEvent, { signal, from = 0, interval = 1000, onBatch } = {}) {
  let next = from
  let failures = 0
  for (;;) {
    let data
    try {
      const response = await fetch(`${url}${url.includes("?") ? "&" : "?"}da=${next}`,
                                   { headers: { Accept: "application/json" }, cache: "no-store", signal })
      if (!response.ok) throw new Error(`il server ha risposto con l'errore ${response.status}`)
      data = await response.json()
      failures = 0
    } catch (error) {
      if (error.name === "AbortError") throw error
      // Un intoppo di rete passeggero non ferma niente: Claude lavora sul server, si riprova.
      failures += 1
      if (failures > 20) throw error
      await wait(Math.min(interval * failures, 5000), signal)
      continue
    }
    onBatch?.(data)
    data.events.forEach(onEvent)
    next = data.next
    if (data.finished) return next
    await wait(interval, signal)
  }
}

function wait(ms, signal) {
  return new Promise((resolve, reject) => {
    const timer = setTimeout(resolve, ms)
    signal?.addEventListener("abort", () => { clearTimeout(timer); reject(new DOMException("Interrotto", "AbortError")) }, { once: true })
  })
}
