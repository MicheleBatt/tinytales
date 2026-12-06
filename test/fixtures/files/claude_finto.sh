#!/bin/sh
# Al posto di Claude Code nei test di AssistantRunner#run: legge il messaggio e risponde come lo stream vero.
cat > /dev/null
echo '{"type":"system","subtype":"init","session_id":"sessione-finta"}'
echo '{"type":"stream_event","event":{"type":"content_block_start","content_block":{"type":"text"}}}'
echo '{"type":"stream_event","event":{"type":"content_block_delta","delta":{"type":"text_delta","text":"Fatto"}}}'
echo '{"type":"result","subtype":"success","is_error":false,"result":"Fatto"}'
