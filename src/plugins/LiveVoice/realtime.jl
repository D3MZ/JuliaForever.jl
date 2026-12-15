function livevoice(voice::LiveVoice, readaudio, play, caption, ready, stopped; connect=HTTP.WebSockets.open)
    (; token, model) = voice
    url = "wss://api.openai.com/v1/realtime"
    try
        connect(url; query=(; model), headers=collect(bearerheaders(token)), redirect=false,
            connect_timeout=10, response_header_timeout=15, write_idle_timeout=10, suppress_close_error=true) do socket
            realtimevoice(socket, voice, readaudio, play, caption, ready, stopped)
        end
    catch error
        error isa InterruptException && rethrow()
        stopped[] || throw(error isa VoiceError ? error : VoiceError("Could not connect to OpenAI live voice. Check OPENAI_API_KEY and Realtime access."))
        voice
    end
end

function realtimevoice(socket, voice::LiveVoice, readaudio, play, caption, ready, stopped)
    send = voicesender(socket)
    tool = (type="function", name="agent", description="Delegate a spoken task, including its context, to a tool-enabled agent in this chat.", parameters=schema(Prompt))
    format = (type="audio/pcm", rate=LIVE_AUDIO_RATE)
    audio = (input=(; format, transcription=(model=voice.transcription,), turn_detection=(type="server_vad",)),
        output=(; format, voice=voice.speaker))
    timer = Timer(_ -> stopped[] && close(socket), 0.05; interval=0.05)
    sender = nothing
    failure = Ref{Union{Nothing,VoiceError}}(nothing)
    try
        send((type="session.update", session=(type="realtime", instructions=voice.instructions, tools=(tool,), output_modalities=("audio",), audio)))
        for message in socket
            stopped[] && break
            event = jsoninput(message)
            kind = event.type
            if kind == "session.updated" && sender === nothing
                ready()
                sender = @async try
                    while !stopped[]
                        data = readaudio()
                        isempty(data) && break
                        send((type="input_audio_buffer.append", audio=base64encode(data)))
                    end
                catch error
                    stopped[] || (failure[] = error isa VoiceError ? error : VoiceError("Live voice audio could not be sent."))
                finally
                    stopped[] || close(socket)
                end
            elseif kind == "response.output_audio.delta"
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
                    delegatevoice!(call.call_id, prompt, () -> !stopped[] && !HTTP.WebSockets.isclosed(socket)) do text
                        send((type="conversation.item.create", item=(type="function_call_output", call_id=call.call_id, output=text)))
                        Threads.atomic_sub!(remaining, 1) == 1 && send((type="response.create",))
                    end
                end
            elseif kind == "error"
                throw(VoiceError("OpenAI rejected a live voice request. Check that your Realtime model supports audio."))
            end
        end
    finally
        close(timer)
    end
    failure[] === nothing || throw(failure[])
    voice
end
