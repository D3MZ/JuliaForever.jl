function livevoice(voice::LiveVoice, readaudio, play, caption, ready, stopped; connect=HTTP.WebSockets.open)
    (; token, model) = voice
    url = "wss://api.openai.com/v1/realtime"
    connect(url; query=(; model), headers=collect(bearerheaders(token)), redirect=false,
        connect_timeout=10, response_header_timeout=15, write_idle_timeout=10) do socket
        realtimevoice(socket, voice, readaudio, play, caption, ready, stopped)
    end
end

function realtimevoice(socket, voice::LiveVoice, readaudio, play, caption, ready, stopped)
    send = voicesender(socket)
    tool = (type="function", name="agent", description="Delegate a spoken task, including its context, to a tool-enabled agent in this chat.", parameters=schema(Prompt))
    format = (type="audio/pcm", rate=LIVE_AUDIO_RATE)
    audio = (input=(; format, transcription=(model=voice.transcription,), turn_detection=(type="server_vad",)),
        output=(; format, voice=voice.speaker))
    function listen()
        ready()
        @async try
            chunks = (readaudio() for _ in Iterators.takewhile(_ -> !stopped[], Iterators.repeated(voice)))
            for data in Iterators.takewhile(!isempty, chunks)
                send((type="input_audio_buffer.append", audio=base64encode(data)))
            end
        finally
            stopped[] || close(socket)
        end
    end
    send((type="session.update", session=(type="realtime", instructions=voice.instructions, tools=(tool,), output_modalities=("audio",), audio)))
    voiceevents(socket, () -> !stopped[], listen) do event, active
        kind = event.type
        if kind == "response.output_audio.delta"
            play((data=event.delta, sampleRate=LIVE_AUDIO_RATE, numChannels=1))
        elseif kind == "conversation.item.input_audio_transcription.completed"
            transcript!("You", event.transcript, caption)
        elseif kind == "response.output_audio_transcript.done"
            transcript!("Julia", event.transcript, caption)
        elseif kind == "response.done"
            calls = filter(item -> item.type == "function_call" && item.name == "agent", event.response.output)
            remaining = Threads.Atomic{Int}(length(calls))
            for call in calls
                prompt = get(jsoninput(call.arguments), :prompt, "")
                delegatevoice!(call.call_id, prompt, active) do text
                    send((type="conversation.item.create", item=(type="function_call_output", call_id=call.call_id, output=text)))
                    Threads.atomic_sub!(remaining, 1) == 1 && send((type="response.create",))
                end
            end
        end
    end
    voice
end
