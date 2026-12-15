function runterminal(model; fps, on_terminal, io, input, tty_out=nothing, tty_size=nothing, on_stdout=nothing, on_stderr=nothing)
    previous = INPUT_IO[]
    input === nothing || (INPUT_IO[] = input)
    try
        Tachikoma.with_terminal(; io, tty_out, tty_size, on_stdout, on_stderr) do terminal
            on_terminal === nothing || on_terminal(terminal)
            init!(model, terminal)
            Tachikoma._load_layout_prefs!(model)
            try
                frames!(model, terminal, round(UInt64, 10^9 / fps))
            finally
                Tachikoma._save_layout_prefs!(model)
            end
        end
    finally
        INPUT_IO[] = previous
        cleanup!(model)
    end
end

function frames!(model, terminal, period)
    input = Tachikoma._input_io()
    resized = Ref(false)
    watcher = watchresize!(input, resized)
    try
        frames!(model, terminal, period, input, resized)
    finally
        watcher === nothing || close(watcher)
    end
end

watchresize!(input, resized) = nothing
function watchresize!(input::Base.TTY, resized)
    Base.SignalCondition(Base.SIGWINCH) do _
        lock(input.cond) do
            resized[] = true
            notify(input.cond)
        end
    end
end

function frames!(model, terminal, period, input, resized)
    deadline = time_ns()
    while !should_quit(model)
        duration = signed(deadline - time_ns()) / 10^9
        if duration <= 0 || invokelatest(has_pending_output, model)
            yield()
        elseif Tachikoma._win_console_input()
            inputevent!(model, Tachikoma.poll_event(duration))
        else
            pace(input, duration, resized)
        end
        while Tachikoma.INPUT_ACTIVE[] && Tachikoma._input_available()
            inputevent!(model, Tachikoma._read_next_event())
        end
        tasks = task_queue(model)
        tasks === nothing || Tachikoma.drain_tasks!(Fix1(inputevent!, model), tasks)

        # A redraw for input does not move the regular frame deadline.
        now = time_ns()
        now >= deadline && (deadline = max(deadline + period, now))
        invokelatest(pre_render!, model)
        Tachikoma.draw!(terminal) do frame
            invokelatest(Tachikoma.view, model, frame)
        end
        invokelatest(post_render!, model)
    end
end

inputevent!(model, ::Nothing) = nothing
inputevent!(model, event) = invokelatest(update!, model, event)
inputevent!(model, event::KeyEvent) = (event.action !== key_release || handle_all_key_actions(model)) && invokelatest(update!, model, event)

pace(input, duration, resized) = iszero(bytesavailable(input)) && sleep(duration)

function pace(input::Base.LibuvStream, duration, resized)
    if iszero(bytesavailable(input))
        Base.start_reading(input)
        # Input, resize, and the frame timer wake the same render loop.
        condition = input.cond
        timer = Timer(_ -> lock(() -> notify(condition), condition), duration)
        try
            lock(condition) do
                !resized[] && isopen(timer) && iszero(bytesavailable(input)) && wait(condition)
                resized[] = false
            end
        finally
            close(timer)
        end
    end
end
