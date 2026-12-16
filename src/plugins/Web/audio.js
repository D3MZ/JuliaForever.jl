import { plainMessage } from './workspace.js';

const formats = ['audio/mp4', 'audio/webm;codecs=opus', 'audio/webm', 'audio/ogg;codecs=opus'];
const Audio = window.AudioContext ?? window.webkitAudioContext;
const microphone = () => navigator.mediaDevices.getUserMedia({ audio: { echoCancellation: true, noiseSuppression: true } });
const release = stream => stream?.getTracks().forEach(track => track.stop());
const browserError = error => error.name === 'NotAllowedError' ? 'Microphone permission was denied.' : error.name === 'NotFoundError' ? 'No microphone is available.' : error.message;

export function audio(request, drafts, notify, changed, client) {
  const dictate = document.querySelector('#dictate-button');
  const voice = document.querySelector('#voice-button');
  const cancel = document.querySelector('#cancel-dictation');
  const panel = document.querySelector('#live-call');
  const status = document.querySelector('#call-status');
  const captions = document.querySelector('#call-captions');
  const mute = document.querySelector('#mute-call');
  const enable = document.querySelector('#enable-audio');
  let recording, call, actions = [], connected = false;
  const liveVoice = () => actions.find(action => action.id === 'live_voice' && action.kind === 'session');

  function render() {
    const dictation = actions.find(action => action.id === 'dictation' && action.kind === 'draft');
    const live = liveVoice();
    dictate.hidden = !recording && !dictation;
    dictate.disabled = recording ? recording.stage === 'Transcribing…' : !connected || Boolean(call);
    dictate.ariaPressed = String(Boolean(recording));
    dictate.title = recording?.stage === 'Recording' ? 'Transcribe recording' : dictation?.label ?? 'Dictate';
    dictate.setAttribute('aria-label', dictate.title);
    cancel.hidden = !recording;
    document.querySelector('.wave').hidden = recording?.stage !== 'Recording';
    voice.hidden = !call && !live;
    voice.disabled = !call && (!connected || Boolean(recording));
    voice.ariaPressed = String(Boolean(call));
    voice.setAttribute('aria-label', live?.label ?? 'Live voice');
    panel.hidden = !call;
    status.textContent = call?.stage ?? '';
    enable.hidden = !call?.awaitingAudio;
    mute.hidden = Boolean(call?.awaitingAudio);
    mute.disabled = !call?.stream;
    mute.ariaPressed = String(Boolean(call?.muted));
    changed();
  }

  function stopRecording() {
    const state = recording;
    recording = null;
    state?.abort.abort();
    if (state?.recorder?.state === 'recording') state.recorder.stop();
    release(state?.stream);
    render();
  }

  async function transcribe(state) {
    release(state.stream);
    if (recording !== state) return;
    state.stage = 'Transcribing…';
    render();
    try {
      const mime = state.recorder.mimeType || state.chunks[0]?.type;
      const body = new Blob(state.chunks, { type: mime });
      if (!body.size) throw new Error('No audio was recorded.');
      const { text } = await request('/dictation', { method: 'POST', body, signal: state.abort.signal }, state.session);
      if (recording === state) {
        if (text?.trim()) { drafts.insert(state.session, state.row, state.position, text.trim()); }
        else notify('No speech recognized.');
      }
    } catch (error) {
      if (recording === state) notify(browserError(error), true);
    } finally {
      if (recording === state) stopRecording();
    }
  }

  async function record(session) {
    if (recording) {
      if (recording.stage === 'Recording') {
        recording.stage = 'Transcribing…';
        render();
        recording.recorder.stop();
        release(recording.stream);
      } else if (recording.stage !== 'Transcribing…') stopRecording();
      return;
    }
    if (!navigator.mediaDevices?.getUserMedia || !window.MediaRecorder) {
      notify('Dictation needs microphone access in a secure browser.', true);
      return;
    }
    const state = recording = { session, row: drafts.active, position: drafts.position, stage: 'Opening microphone…', abort: new AbortController(), chunks: [] };
    render();
    try {
      const stream = await microphone();
      if (recording !== state) { release(stream); return; }
      state.stream = stream;
      const mimeType = formats.find(type => MediaRecorder.isTypeSupported(type));
      state.recorder = new MediaRecorder(stream, mimeType ? { mimeType } : undefined);
      state.recorder.ondataavailable = event => { if (event.data.size) state.chunks.push(event.data); };
      state.recorder.onstop = () => transcribe(state);
      state.recorder.onerror = event => { if (recording === state) { stopRecording(); notify(event.error?.message ?? 'Recording failed.', true); } };
      state.recorder.start();
      state.stage = 'Recording';
      render();
    } catch (error) {
      if (recording === state) { stopRecording(); notify(browserError(error), true); }
    }
  }

  function end(message, error = false) {
    const state = call;
    call = null;
    if (state) {
      release(state.stream);
      clearTimeout(state.deadline);
      state.capture?.disconnect();
      state.socket?.close();
      state.context?.close().catch(() => {});
      state.peer?.close();
      if (state.player) state.player.srcObject = null;
    }
    render();
    if (message) notify(message, error);
  }

  function play(state, bytes) {
    const { context, rate } = state;
    const pcm = new DataView(bytes);
    if (!rate || !pcm.byteLength || pcm.byteLength % 2) return;
    const buffer = context.createBuffer(1, pcm.byteLength / 2, rate);
    const samples = buffer.getChannelData(0);
    for (let i = 0; i < samples.length; i++) samples[i] = pcm.getInt16(i * 2, true) / 32768;
    const source = context.createBufferSource();
    source.buffer = buffer;
    source.connect(context.destination);
    const next = Math.max(context.currentTime, state.playedUntil);
    source.start(next);
    state.playedUntil = next + buffer.duration;
  }

  function connectedPeer(state) {
    if (call !== state || !state.started || state.peer.connectionState !== 'connected') return;
    clearTimeout(state.deadline);
    state.stream.getAudioTracks().forEach(track => { track.enabled = !state.muted; });
    state.joined = true;
    state.stage = state.awaitingAudio ? 'Audio paused' : 'Listening';
    render();
  }

  async function receive(state, { data }) {
    if (call !== state) return;
    if (data instanceof ArrayBuffer) { play(state, data); return; }
    const packet = JSON.parse(data);
    if (packet.kind === 'answer') {
      await state.peer.setRemoteDescription({ type: 'answer', sdp: packet.sdp });
    } else if (packet.kind === 'ready' && state.peer) {
      state.started = true;
      connectedPeer(state);
    } else if (packet.kind === 'ready' && !state.capture) {
      state.rate = packet.rate;
      state.capture = new AudioWorkletNode(state.context, 'capture', { processorOptions: { rate: state.rate } });
      state.capture.port.onmessage = ({ data }) => { if (state.socket.readyState === WebSocket.OPEN) state.socket.send(data); };
      state.context.createMediaStreamSource(state.stream).connect(state.capture);
      state.capture.connect(state.context.destination);
      state.stage = 'Listening';
      render();
    } else if (packet.kind === 'caption') {
      captions.append(plainMessage(packet.text, packet.role === 'You'));
      captions.scrollTop = captions.scrollHeight;
    } else if (packet.kind === 'error') end(packet.text, true);
  }

  function openSocket(state, session, sdp) {
    const url = new URL('/live-voice', location.href);
    url.protocol = location.protocol === 'https:' ? 'wss:' : 'ws:';
    url.searchParams.set('session', session);
    url.searchParams.set('client', client);
    const socket = state.socket = new WebSocket(url);
    socket.binaryType = 'arraybuffer';
    if (sdp) socket.onopen = () => socket.send(JSON.stringify({ sdp }));
    socket.onmessage = event => receive(state, event).catch(error => {
      if (call === state) end(browserError(error), true);
    });
    socket.onclose = event => { if (call === state) end(event.wasClean ? 'Live voice ended.' : 'Live voice disconnected.', !event.wasClean); };
  }

  async function resumeAudio(state) {
    if (state.player) {
      try {
        await state.player.play();
        state.awaitingAudio = false;
      } catch (error) {
        if (error.name !== 'NotAllowedError') throw error;
        state.awaitingAudio = true;
      }
      connectedPeer(state);
    } else await state.context?.resume();
  }

  async function startPeer(state, session) {
    const peer = state.peer = new RTCPeerConnection();
    state.player = new window.Audio();
    peer.ontrack = ({ track }) => {
      if (call !== state) return;
      state.player.srcObject = new MediaStream([track]);
      resumeAudio(state).catch(error => { if (call === state) end(browserError(error), true); });
    };
    peer.onconnectionstatechange = () => {
      if (call !== state) return;
      if (peer.connectionState === 'failed') end('Live voice could not connect.', true);
      else connectedPeer(state);
    };
    for (const track of state.stream.getAudioTracks()) {
      track.enabled = false;
      peer.addTrack(track, state.stream);
    }
    peer.createDataChannel('oai-events');
    await peer.setLocalDescription(await peer.createOffer());
    if (peer.iceGatheringState !== 'complete') {
      await new Promise(resolve => {
        function gathered() {
          clearTimeout(timeout);
          peer.removeEventListener('icegatheringstatechange', check);
          resolve();
        }
        function check() { if (peer.iceGatheringState === 'complete') gathered(); }
        const timeout = setTimeout(gathered, 2000);
        peer.addEventListener('icegatheringstatechange', check);
      });
    }
    if (call !== state) return;
    state.deadline = setTimeout(() => { if (call === state) end('Live voice connection timed out.', true); }, 45000);
    openSocket(state, session, peer.localDescription.sdp);
  }

  async function startPcm(state, session) {
    const context = state.context = new Audio();
    context.onstatechange = () => {
      if (call === state && state.capture) {
        state.awaitingAudio = context.state !== 'running';
        state.stage = state.awaitingAudio ? 'Audio paused' : 'Listening';
        render();
      }
    };
    state.awaitingAudio = context.state !== 'running';
    render();
    await Promise.all([context.resume(), context.audioWorklet.addModule('/capture.js')]);
    if (call !== state) return;
    state.awaitingAudio = false;
    render();
    openSocket(state, session);
  }

  async function start(session) {
    if (call) { end(); return; }
    const webrtc = liveVoice()?.transport === 'webrtc';
    if (!navigator.mediaDevices?.getUserMedia || (webrtc ? !window.RTCPeerConnection : !Audio || !window.AudioWorkletNode)) {
      notify('Live voice needs microphone access in a supported browser.', true);
      return;
    }
    const state = call = { stage: 'Opening microphone…', playedUntil: 0 };
    captions.replaceChildren();
    state.session = session;
    render();
    try {
      const stream = await microphone();
      if (call !== state) { release(stream); return; }
      state.stream = stream;
      stream.getAudioTracks().forEach(track => track.addEventListener('ended', () => { if (call === state) end('Microphone disconnected.', true); }));
      state.stage = 'Connecting…';
      render();
      await (webrtc ? startPeer : startPcm)(state, session);
    } catch (error) {
      if (call === state) end(browserError(error), true);
    }
  }

  enable.onclick = () => { if (call) resumeAudio(call).catch(error => notify(browserError(error), true)); };
  mute.onclick = () => {
    if (call?.stream) {
      call.muted = !call.muted;
      call.stream.getAudioTracks().forEach(track => { track.enabled = !call.muted && (!call.peer || call.joined); });
      if (!call.muted) resumeAudio(call).catch(error => notify(browserError(error), true));
      render();
    }
  };
  document.querySelector('#end-call').onclick = () => end();
  cancel.onclick = stopRecording;
  window.addEventListener('pagehide', () => { stopRecording(); end(); });

  return {
    record, start, stop() { stopRecording(); end(); },
    configure(contributions, online) { actions = contributions; connected = online; render(); },
    get status() { return recording?.stage ?? ''; },
  };
}
