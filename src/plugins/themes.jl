import Tachikoma
import Tachikoma: truncate_to_width, TextInput, TextArea, Style, Span, Rect, Frame, Cell, Theme, ScrollPane, Button, Block, ListItem, SelectableList, KeyEvent, MouseEvent, TaskEvent, TaskQueue, NoColor, Fixed, Fill, PlainButton, ButtonStyle, BracketButton, ColorRGBA, WidgetScroll, ProgressList, ProgressItem, TabBar, BracketTabs, TabBarStyle, Paragraph, PixelImage, tstyle, render, margin, anchor, center, set_string!, intrinsic_size, set_value!, handle_key!, handle_mouse!, set_content!, set_text!, set_theme!, set_light_mode!, split_layout, clipboard_copy!, cell_pixels, animations_enabled, previous_buf, toggle_mouse!, spawn_task!, buf_index, RESET, key_repeat, key_release, key_press, mouse_left, mouse_release, mouse_press, mouse_drag, BARS_V, TRANSPARENT, Vertical, word_wrap, WIDE_CHAR_PAD, ALL_THEMES, LIGHT_THEMES, DARK_THEMES, update!, should_quit, cleanup!, set_wake!, has_pending_output, task_queue, pre_render!, post_render!, clear!, to_rgb, set!, Layout, app, INPUT_IO, set_raw_mode!, terminal_size, gfx_none, gfx_sixel, init!, Separator, StatusBar, TestBackend, GraphicsRegion, PixelSnapshot, export_svg, set_size!, KITTY_KEYBOARD_QUERY, KITTY_KEYBOARD_ON, SIXEL_AREA_PX, gfx_kitty, GRAPHICS_PROTOCOL, load_pixels!, SPINNER_BRAILLE, raw_capture_enabled, enable_raw_capture!, disable_raw_capture!, last_event_raw, tokenize_code, token_style, task_pending, task_running, task_done, task_error, task_skipped, handle_all_key_actions, BigText, Buffer, right, bottom, value, text, theme

themes(light) = light ? LIGHT_THEMES : DARK_THEMES
islight(theme) = theme in LIGHT_THEMES
themelabel(theme) = titlecase(replace(theme.name, '_' => ' '))
themegroup(light) = light ? "Light" : "Dark"

findtheme(value) = nothing
function findtheme(value::AbstractString)
    name = replace(lowercase(strip(value)), r"[\s-]+" => "_")
    index = findfirst(theme -> theme.name == name, ALL_THEMES)
    index === nothing ? nothing : ALL_THEMES[index]
end

palette(settings) = something(findtheme(get(settings, :theme, nothing)), first(ALL_THEMES))

themestatus(theme) = "Theme: $(themelabel(theme))"
function settheme!(host, theme)
    lock(host.state) do value
        status = setpreferences!(host, (; theme=theme.name), themestatus(theme))
        publishhost(host, Notice(value[].active, :appearance, :theme, theme))
        status
    end
end

themeoptions() = "Themes: " * join((theme.name for theme in ALL_THEMES), ", ")
function dispatchcommand(host, selected, ::Val{:themes}, argument)
    theme = findtheme(argument)
    theme === nothing ? themeoptions() : settheme!(host, theme)
end
