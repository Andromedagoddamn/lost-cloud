import React, { useEffect, useRef, useState } from 'react';
import { Mic } from 'lucide-react';

export default function Karaoke({ disabled }) {
  const dialog = useRef(null);
  const session = useRef(null);
  const [volume, setVolume] = useState(0);
  const [status, setStatus] = useState('');

  useEffect(() => {
    function stopOnHide() {
      if (document.hidden) {
        stopSession(session);
        dialog.current?.close();
      }
    }
    const element = dialog.current;
    document.addEventListener('visibilitychange', stopOnHide);
    return () => {
      document.removeEventListener('visibilitychange', stopOnHide);
      element.close();
      stopSession(session);
    };
  }, []);

  async function start() {
    dialog.current.showModal();
    setVolume(0);
    setStatus('Запрашиваем доступ к микрофону…');
    const AudioContext = window.AudioContext || window.webkitAudioContext;
    if (!window.isSecureContext || !navigator.mediaDevices?.getUserMedia || !AudioContext) {
      setStatus('Для микрофона открой LostCloud по HTTPS в Safari.');
      return;
    }

    const attempt = {};
    session.current = attempt;
    let step = 'Аудиосессия';
    try {
      const audioSession = navigator.audioSession;
      if (audioSession) {
        attempt.restoreAudioSession = audioSession.type;
        audioSession.type = 'play-and-record';
      }
      step = 'Вывод звука';
      attempt.context = new AudioContext({ latencyHint: 'interactive' });
      step = 'Микрофон';
      await Promise.all([
        attempt.context.resume().catch((error) => {
          throw new Error(`Вывод звука: ${error.name} — ${error.message}`, { cause: error });
        }),
        navigator.mediaDevices.getUserMedia({ audio: true }).then((stream) => {
          if (session.current !== attempt) {
            stream.getTracks().forEach((track) => track.stop());
            return;
          }
          attempt.stream = stream;
        }),
      ]);
      if (session.current !== attempt) return;

      step = 'Подключение голоса';
      const { context, stream } = attempt;
      attempt.gain = context.createGain();
      attempt.gain.gain.value = 0;
      context.createMediaStreamSource(stream).connect(attempt.gain).connect(context.destination);
      stream.getAudioTracks().forEach((track) => {
        track.onended = () => {
          if (session.current !== attempt) return;
          stopSession(session);
          setStatus('Микрофон отключился. Закрой окно и открой караоке снова.');
        };
      });
      setStatus('');
    } catch (error) {
      if (session.current !== attempt) return;
      stopSession(session);
      setStatus(
        error.name === 'NotAllowedError'
          ? `Safari не дал доступ к микрофону. Проверь разрешение для сайта (${error.message || error.name}).`
          : error.cause
            ? error.message
            : `${step}: ${error.name || 'Ошибка'} — ${error.message || 'Safari прервал запуск'}`,
      );
    }
  }

  return (
    <div className="karaoke">
      <button
        className="icon-button karaoke-toggle"
        type="button"
        aria-label="Караоке"
        title="Караоке"
        disabled={disabled}
        onClick={start}
      >
        <Mic size={18} />
      </button>
      <dialog
        ref={dialog}
        className="karaoke-dialog"
        aria-label="Караоке"
        onClose={() => stopSession(session)}
      >
        <h2>Караоке</h2>
        <p role="status" hidden={!status}>
          {status}
        </p>
        <label>
          Мой голос · {Math.round(volume * 100)}%
          <input
            type="range"
            min="0"
            max="1"
            step="0.01"
            value={volume}
            disabled={Boolean(status)}
            onChange={(event) => {
              const value = Number(event.target.value);
              const active = session.current;
              if (!active?.gain) return;
              const { context, gain } = active;
              gain.gain.setTargetAtTime(value, context.currentTime, 0.02);
              setVolume(value);
            }}
          />
        </label>
        <button type="button" onClick={() => dialog.current.close()}>
          Выключить караоке
        </button>
      </dialog>
    </div>
  );
}

function stopSession(session) {
  const active = session.current;
  session.current = null;
  active?.stream?.getTracks().forEach((track) => track.stop());
  if (active?.restoreAudioSession && navigator.audioSession) {
    navigator.audioSession.type = active.restoreAudioSession;
  }
  if (active?.context && active.context.state !== 'closed') {
    void active.context.close().catch(() => {});
  }
}
