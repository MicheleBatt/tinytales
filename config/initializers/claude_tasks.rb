# Il registro dei lavori di Claude vivi (ClaudeTask, app/services/claude_task.rb): sta qui, fuori dal codice che
# Rails ricarica in sviluppo. Se stesse nella classe, a ogni ricaricamento (basta modificare un file dell'app)
# l'elenco ripartirebbe vuoto: i lavori ancora in corso sembrerebbero interrotti e la barra «Claude sta lavorando»
# sparirebbe, mentre Claude continua.
CLAUDE_TASKS_LIVE = {} # rubocop:disable Style/MutableConstant
CLAUDE_TASKS_LOCK = Mutex.new
