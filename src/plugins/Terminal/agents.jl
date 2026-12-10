mutable struct AgentsPanel
    source::Union{Nothing,SessionTable{RunHandle}}
    runs::Vector{RunHandle}
    labels::Vector{String}
    width::Int
    statuses::Vector{Pair{Symbol,UInt64}}
    items::Vector{Tachikoma.ProgressItem}
    scroll::Tachikoma.WidgetScroll
end

function AgentsPanel()
    items = Tachikoma.ProgressItem[]
    AgentsPanel(nothing, RunHandle[], String[], 0, Pair{Symbol,UInt64}[], items, Tachikoma.WidgetScroll(Tachikoma.ProgressList(items)))
end

preview(::AgentsPanel, theme) = theme
agenthost(callback) = nothing
agenthost(callback::Base.Fix1{typeof(submit),H}) where {H<:Host} = callback.x

function agentlabel(state, run::RunHandle)
    chat = owner(state, run.session)
    input = chat === run.session ? run.input : first(run.initial.history)
    agentlabel(chat, input)
end

agentlabel(chat, input) = string(chat)
function agentlabel(chat, input::UserMessage)
    prompt = join(split(terminaltext(eventtext(input))), ' ')
    isempty(prompt) ? string(chat) : "$chat · $prompt"
end

progress(::Val{:queued}) = Tachikoma.task_pending
progress(::Union{Val{:running},Val{:stopping}}) = Tachikoma.task_running
progress(::Val{:complete}) = Tachikoma.task_done
progress(::Val{:failed}) = Tachikoma.task_error
progress(::Val{:stopped}) = Tachikoma.task_skipped

function refresh!(panel::AgentsPanel, state)
    if panel.source !== state.runs
        panel.source = state.runs
        panel.runs = agents(state)
        panel.labels = [filter(isprint, agentlabel(state, run)) for run in panel.runs]
        resize!(panel.items, length(panel.runs))
        fill!(resize!(panel.statuses, length(panel.runs)), :ready => zero(UInt64))
    end
    nothing
end

function drawagents!(model, panel, frame)
    host = agenthost(model.submit)
    refresh!(panel, lock(value -> value[], host.state))
    hint = "↑↓ Scroll   Esc Close"
    available = isempty(panel.runs) ? textwidth(hint) : frame.area.width - 4
    inner = preferencepanel(frame.buffer, frame.area, "Agents", available, max(1, length(panel.runs)) + 2)
    footer = Tachikoma.anchor(inner, inner.width, Int(inner.height >= 3); v=:bottom)
    rows = Tachikoma.margin(inner; bottom=footer.height)
    muted = Tachikoma.tstyle(:text_dim)
    if isempty(panel.runs)
        preferenceline!(frame.buffer, rows, "No agent runs", muted)
    else
        now = time_ns()
        width = rows.width - Int(length(panel.runs) > rows.height)
        for i in eachindex(panel.runs, panel.labels)
            run = panel.runs[i]
            state, seconds = runstate(run), runseconds(run, now)
            status = state => seconds
            if width != panel.width || status !== panel.statuses[i]
                detail = runcaption(state, seconds)
                label = Tachikoma.truncate_to_width(panel.labels[i], max(width - textwidth(detail) - 4, width ÷ 2))
                panel.items[i] = Tachikoma.ProgressItem(label; status=progress(Val(state)), detail)
                panel.statuses[i] = status
            end
        end
        panel.width = width
        scroll = panel.scroll
        tick = model.terminal === nothing ? 0 : model.terminal.frame_count
        scroll.widget = Tachikoma.ProgressList(panel.items; tick)
        scroll.virtual_height = length(panel.items)
        Tachikoma.render(scroll, rows, frame.buffer)
    end
    preferenceline!(frame.buffer, footer, hint, muted)
end

function dispatchkey!(model, panel::AgentsPanel, event)
    event.key in (:escape, :ctrl_c) ? picker!(model, nothing) : Tachikoma.handle_key!(panel.scroll, event)
end

dispatchmouse!(model, panel::AgentsPanel, event) = !(event.shift || event.alt || event.ctrl) && Tachikoma.handle_mouse!(panel.scroll, event) !== :none
pasteinto!(model, ::AgentsPanel, draft) = nothing
