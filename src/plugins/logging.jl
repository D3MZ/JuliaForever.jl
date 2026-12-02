using Logging: @info

function lognotice(notice::Notice)
    @info "agent" session=notice.session run=notice.run event=notice.kind
end
