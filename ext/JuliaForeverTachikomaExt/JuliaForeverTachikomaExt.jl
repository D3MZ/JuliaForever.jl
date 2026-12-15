module JuliaForeverTachikomaExt

import Base: Lockable, RefValue, Fix1, invokelatest, ScopedValues
using Base64: base64decode
using UUIDs: UUID
using JuliaForever
import JuliaForever: Terminal, appterminal, appintro, startable, booted, terminalapp, launchterminal, terminalbuffer, renderterminal, replayintro, replaychat
import JuliaForever: submit, parsecommand, keycommand, modelentry, palette, weburl
import JuliaForever: recipe, signature, incidenttitle, sessiononly, repairmenu, tracedata, repairsink, verify
using JuliaForever: DEFAULTS, IntroSettings, apphost, apppreferences, loadapppreferences, introsettings, registrystate, requireplugins, settings, setpreferences!
using JuliaForever: SessionTable, ChatMessage, owner, conversations, messageids, visible, present!, refreshview, eventtext, restore, sanitize
using JuliaForever: CardKey, GroupKey, ActivityKey, ActivityClock, ToolCard, transcript, activity!, queuelabels!, activitygrouped, activitytime, cardtext, iscode, payload, resulttext, groupkey, grouplabel, callcount, describecall
using JuliaForever: DEFAULTKEYBINDINGS, commanddraft, SLASHCOMMANDS, KeyHints, bindinghelp, bindingmap, fit, keyhints, dispatchcommand, InvalidCommand
using JuliaForever: CostAccount, cost, modeldescription, subscription, ModelCatalogue, ModelEntry, cataloguepolicy, modelcatalogue, iscurrent, ismodelid, modellabel, modelmessage, modelslot, selectmodel!, supportsreasoning, thinkingcaption, thinkinglevels
using JuliaForever: fastsettings, skillpaths, skillname, codexmode, resultbudget, themes, themegroup, themelabel, themestatus, settheme!, findtheme, islight
import JuliaForever: deliver!
using JuliaForever: Decision, questions, shortid, agents, runlabel, runstate, runseconds, runcaption, DisabledCapability, TOOL_TRACE, SCREEN_TARGET, screenagent, setpanel!
using JuliaForever: Bars, Gallery, VisualProblem, VisualSource, assetsource, barvalue, hasvisual, replyparts, visualassets, magickread, rasterinput, pathofasset
using JuliaForever: ChatGPT, Codex, CodexVoice, CodexError, DICTATION_RATE, LIVE_AUDIO_RATE, killprocess, voicemessage, wave, withvoice
using JuliaForever: HTTP, JSON, WebLink, WebPublication, startweb, stopweb, websettings, weblink, issue!, jsoninput
using JuliaForever: Incident, ReportOnly, RepairAction, RepairSink, VerifiedRepair, advice, incident!, repairoptions, report!, failurefields, commandoutput, appbinary, packagepath
using Tachikoma
import Tachikoma: truncate_to_width, Cell, NoColor, previous_buf, toggle_mouse!, buf_index, WIDE_CHAR_PAD, set!, INPUT_IO, set_raw_mode!, terminal_size, KITTY_KEYBOARD_QUERY, KITTY_KEYBOARD_ON, SIXEL_AREA_PX, GRAPHICS_PROTOCOL, raw_capture_enabled, enable_raw_capture!, disable_raw_capture!, last_event_raw
import Tachikoma: init!, update!, should_quit, cleanup!, has_pending_output, task_queue, pre_render!, post_render!, handle_all_key_actions, set_wake!

include("terminal.jl")
include("application.jl")

end
