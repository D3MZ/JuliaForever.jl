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
    send(packet) = HTTP.WebSockets.send(socket, JSON.json(packet))
    format = (type="audio/pcm", rate=LIVE_AUDIO_RATE)
    audio = (input=(; format, transcription=(model=voice.transcription,), turn_detection=(type="server_vad",)),
        output=(; format, voice=voice.speaker))
    timer = Timer(_ -> stopped[] && close(socket), 0.05; interval=0.05)
    sender = nothing
    failure = Ref{Union{Nothing,VoiceError}}(nothing)
    try
        send((type="session.update", session=(type="realtime", instructions=voice.instructions, output_modalities=("audio",), audio)))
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
                caption("You", event.transcript)
            elseif kind == "response.output_audio_transcript.done"
                caption("Julia", event.transcript)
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
