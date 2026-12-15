abstract type Terminal <: Tachikoma.Model end
const TerminalModel = Terminal

struct TerminalPlugin <: Component end
componentname(::Type{TerminalPlugin}) = :terminal
dependencies(::Type{TerminalPlugin}) = (:keybindings,)
component(::Type{TerminalPlugin}, options) = launchterminal
componentcategory(::Type{TerminalPlugin}) = "Interfaces"

function launchterminal end
function terminalbuffer end
function renderterminal end
function appterminal end
function appintro end
function terminalapp end
function startable end
function booted end
function replayintro end
function replaychat end

@settings IntroSettings intro(enabled, motion, boot_after_animation, hit_frames, hold_frames, recoil_frames, prompt_on_frames, prompt_off_frames, confirm_frames)

introsettings(options) = introsettings(IntroSettings(; options...))
function introsettings(settings::IntroSettings)
    settings.hit_frames >= 2 && min(settings.hold_frames, settings.recoil_frames, settings.prompt_on_frames) >= 1 && min(settings.prompt_off_frames, settings.confirm_frames) >= 0 || throw(ArgumentError("Set intro.hit_frames ≥ 2; hold_frames, recoil_frames, and prompt_on_frames ≥ 1; prompt_off_frames and confirm_frames ≥ 0."))
    settings
end
