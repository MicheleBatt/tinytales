# Oscuramento dei volti nei video

- `oscura_volti.py`: lo usa `Assistant::FaceBlur` (`bin/assistant oscura-video RICETTA.json`).
- `face_detection_yunet_2023mar.onnx`: il modello YuNet per trovare i volti, dall'archivio dei modelli di OpenCV
  (https://github.com/opencv/opencv_zoo/tree/main/models/face_detection_yunet, licenza MIT).
- `requirements.txt`: le librerie Python, installate da `bin/setup` in `.venv`. Si possono installare a mano con
  `python3 -m venv .venv && .venv/bin/pip install -r lib/assistant/volti/requirements.txt`.
