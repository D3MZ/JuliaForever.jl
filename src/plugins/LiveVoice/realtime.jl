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
    function respond(calls, text)
        for call_id in calls
            send((type="conversation.item.create", item=(; type="function_call_output", call_id, output=text)))
        end
        send((type="response.create",))
    end
    turns = VoiceTurns(; caption, respond, voice.caption_seconds)
    sources = Dict{String,String}()
    input = Ref("")
    tool = (type="function", name="agent", description="Request one notebook task for this completed spoken direction. Never call for ordinary conversation.", parameters=schema(NoArguments))
    format = (type="audio/pcm", rate=LIVE_AUDIO_RATE)
    audio = (input=(; format, transcription=(model=voice.transcription,), turn_detection=(type=voice.detection,)),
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
        elseif kind == "input_audio_buffer.committed"
            input[] = event.item_id
        elseif kind == "response.created"
            sources[event.response.id] = input[]
        elseif kind == "conversation.item.input_audio_transcription.delta"
            subtitle!(turns, event.item_id, "You", event.delta)
        elseif kind == "response.output_audio_transcript.delta"
            subtitle!(turns, event.item_id, "Julia", event.delta)
        elseif kind == "conversation.item.input_audio_transcription.completed"
            transcript!(turns, event.item_id, "You", event.transcript, active)
        elseif kind == "response.output_audio_transcript.done"
            transcript!(turns, event.item_id, "Julia", event.transcript, active)
        elseif kind == "response.done"
            id = pop!(sources, event.response.id)
            calls = String[item.call_id for item in event.response.output if item.type == "function_call" && item.name == "agent"]
            event.response.status == "completed" && !isempty(calls) && handoff!(turns, id, calls, active)
        end
    end
    voice
end
