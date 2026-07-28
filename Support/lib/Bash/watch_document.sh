# -- Functions -----------------------------------------------------------------

# Show an alert box using the dialog tool the application provides, and echo the
# index of the button that was clicked - 0 for the first one. CocoaDialog, which
# this used to call, no longer ships with TextMate.
latex_watch_alert () {
    local style="$1" title="$2" body="$3"
    shift 3

    local args=(--alertStyle "$style" --title "$title" --body "$body")
    local index=1
    local button
    for button in "$@"; do
    	args+=(--button$index "$button")
    	index=$((index + 1))
    done

    "$DIALOG" alert "${args[@]}" |
        /usr/bin/plutil -extract buttonClicked raw -o - -
}

latex_watch () {
    watch_script="$TM_BUNDLE_SUPPORT"/bin/latex_watch.pl

    file="${TM_LATEX_MASTER:-$TM_FILEPATH}"
    dirname="$(dirname "$file")"
    basename="$(basename "$file" .tex)"
    properties_file="${dirname}/.tm_properties"

    # Check whether file is already being watched
    pid_file="$dirname/.$basename.watcher_pid"
    if [ -f "$pid_file" ]; then
    	if [ 2 -eq $(/bin/ps -p $(cat "$pid_file") | /usr/bin/wc -l) ]
    	then
    		clicked=$(latex_watch_alert warning \
    			"LaTeX Watch: File already watched" \
    			"The file '$file' is already being watched. \
Shall I stop watching it?" \
    			"Stop Watching" "Keep Watching")
    		if [ "$clicked" = 0 ]; then
    			kill -KILL $(cat "$pid_file")
    		fi
    		exit
    	fi
    fi

    # Make sure we can find the watch script...
    if [ \! -f "$watch_script" ]; then
    	latex_watch_alert critical \
    		"LaTeX Watch: Could not find script" \
    		"The file '$watch_script' could not be found. \
Make sure you have installed it in the right place." OK > /dev/null
    	exit 1
    fi

    # ... and the Perl interpreter
    if [ -x "/usr/bin/perl" ]; then
    	# We prefer /usr/bin/perl, because we want to use Foundation.pm
    	perl="/usr/bin/perl"
    else
    	type perl || {
    		latex_watch_alert critical \
    			"LaTeX Watch: Could not find Perl" \
    			"I could not locate the perl executable! \
Make sure it's in your PATH ($PATH)." OK > /dev/null
    		exit 1
    	}
    	perl=perl
    fi

    # Say that we have started. This used to be an indeterminate progress bar
    # that the watch script killed once the first compilation was done;
    # $DIALOG has no such window, so it is a tooltip that goes away by itself.
    "$DIALOG" tooltip --text 'LaTeX Watch: Compiling document' > /dev/null

    watch_script_opts="--textmate-pid $PPID"
    if [ -n "$TM_LATEX_WATCH_DEBUG" ]; then
        watch_script_opts="$watch_script_opts --debug"
    fi

    # Create a `.tm_properties` file marking this file as master file. This
    # is only done if you set the environment variable
    # `TM_LATEX_WATCH_SET_MASTER` and there exist no `.tm_properties` file in
    # the folder of the file already.
    if [ ! -e "${properties_file}" ] && \
       [ ! -z ${TM_LATEX_WATCH_SET_MASTER+DEFINED} ]; then
        echo "TM_LATEX_MASTER = \"\$CWD/$(basename "${file}")\"" \
             > "${properties_file}"
    fi

    "$perl" "$watch_script" $watch_script_opts "$file" &>/dev/console &
    jobs -p %% > "$pid_file"
}
