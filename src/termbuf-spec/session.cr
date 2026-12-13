require "./emulator"
require "./feed"
require "./screen"

module TermBuf::Spec
  # A terminal nothing outside this process can see, and the application drawn
  # on it.
  #
  # A session owns three things that a real program would get from the
  # operating system: the pipe the application reads its input from, the
  # emulator the application's output is painted into, and the
  # `TermBuf::Terminal` between them. Everything a spec does goes through one
  # of `#type`, `#press`, `#paste`, `#bytes` or `#resize`, and everything it
  # asks goes through `#screen` — the cells through `Screen#cell`, and the
  # pictures over them through `Screen#placements`.
  class Session
    # How long `#settle` waits before deciding that the application has
    # wedged. A spec that deadlocks should fail rather than hang the suite.
    DEADLINE = 2.seconds

    # What the environment says when nothing else is arranged. A spec runs
    # against Ghostty, so it says so, rather than inheriting whatever terminal
    # the suite happens to be running under.
    ENVIRONMENT = {
      "TERM"                 => "xterm-ghostty",
      "TERM_PROGRAM"         => "ghostty",
      "COLORTERM"            => "truecolor",
      "TERMBUF_CAPS"         => "",
      "TERM_PROGRAM_VERSION" => "",
    }

    # The terminal the application draws on.
    getter terminal : TermBuf::Terminal

    # The emulator the other end of it.
    getter emulator : Emulator

    # Every byte the painter emitted.
    getter feed : Feed

    # The write end of the application's input, which is what `#bytes` puts
    # keystrokes into and what the emulator's replies come back on.
    getter keyboard : IO::FileDescriptor

    # What the capability stage settled on, and what it had to say about it.
    getter capabilities : TermBuf::Capabilities
    getter warnings : Array(String)

    # Whether the terminal answered the probe at all. False for a session given
    # a fixed capability set, which asks nothing.
    getter? probed : Bool

    # How long `#settle` waits.
    property deadline : Time::Span

    # Opens a session, yields it, and closes it however the block leaves.
    def self.open(columns : Int32 = 80, rows : Int32 = 24, *,
                  capabilities : TermBuf::Capabilities? = nil,
                  environment : Hash(String, String) = ENVIRONMENT,
                  deadline : Time::Span = DEADLINE, &)
      session = new columns, rows,
        capabilities: capabilities, environment: environment, deadline: deadline

      begin
        yield session
      ensure
        session.close
      end
    end

    # Builds the whole pretend device.
    #
    # Left to itself the session probes: the application asks what the terminal
    # can do, the emulator answers as Ghostty would, and the answers arrive on
    # the input pipe. Passing *capabilities* skips that and pins the session to
    # a fixed profile, which is what a spec wants when the point is to check
    # behaviour on a terminal that cannot do something.
    def initialize(@columns : Int32, @rows : Int32, *,
                   capabilities : TermBuf::Capabilities? = nil,
                   environment : Hash(String, String) = ENVIRONMENT,
                   @deadline : Time::Span = DEADLINE)
      reader, @keyboard = IO.pipe
      @reader = reader

      # The emulator's replies go up the same pipe the spec types into. From
      # inside the application there is no difference between the two, which is
      # exactly the point: a query answers itself.
      keyboard = @keyboard
      @emulator = Emulator.new @columns, @rows do |reply|
        keyboard.write reply
        keyboard.flush
      end

      @feed = Feed.new @emulator
      tty = TermBuf::Tty.new reader, @feed, managed: false

      pending = Bytes.empty
      quirks = TermBuf::Quirk::None

      if capabilities
        @capabilities = capabilities
        @warnings = [] of String
        @probed = false
      else
        resolved = TermBuf::CapabilityResolver.resolve env: environment,
          input: reader, output: @feed
        @capabilities = resolved.capabilities
        @warnings = resolved.warnings
        @probed = resolved.probed
        pending = resolved.input
        quirks = resolved.quirks
      end

      @terminal = TermBuf::Terminal.new tty,
        capabilities: @capabilities,
        size: TermBuf::ScreenSize.new(@columns, @rows),
        pending_input: pending,
        warnings: @warnings,
        quirks: quirks,
        signals: false

      # A real window is resized by a person dragging it, and the rate limit is
      # there so that a burst of sizes costs one repaint. A spec resizes once
      # and means it, so the limit is off and every resize is issued straight
      # away.
      @terminal.resize_interval = Time::Span.zero
      pin_cell_size
      @terminal.start
    end

    # Tells the image store how large one of this emulator's cells is.
    #
    # Left alone the driver reads that from `TIOCGWINSZ`, and a session's
    # terminal is a pipe rather than a device, so the ioctl falls through to the
    # process's own standard output — the terminal the suite is being run in. A
    # spec would then be asserting against whatever cell size the person running
    # it happens to have, and the same spec would pass in one window and fail in
    # another. The emulator's cell is a fixed `Emulator::CELL_WIDTH` by
    # `Emulator::CELL_HEIGHT`, so that is what it is told, and a spec working out
    # where a picture should land can use the same two constants.
    #
    # Said again after a resize, because the driver asks the ioctl again there: a
    # window resized by changing the font is a resize too.
    private def pin_cell_size : Nil
      @terminal.images.cell_size = {Emulator::CELL_WIDTH.to_i, Emulator::CELL_HEIGHT.to_i}
    end

    # Cells across.
    getter columns : Int32

    # Cells down.
    getter rows : Int32

    # What the emulator is showing.
    def screen : Screen
      Screen.new @emulator
    end

    # What this session's emulator would hold for a cell drawn in *style*.
    #
    # The style is narrowed first, by the same encoder logic the painter uses:
    # RGB stepped down to 256 or 16 colours, a bright foreground turned into
    # its base colour plus bold, attributes the terminal lacks dropped. Colours
    # then resolve through the emulator's palette as it stands, so an OSC 4
    # change counts. Compare it against `Cell#look`.
    #
    # Superscript, subscript and the link have nowhere to go on a cell and are
    # left out. Reverse stays a flag and the colours are not swapped, which is
    # what a cell reports too.
    def look(style : TermBuf::Style) : Look
      narrowed = narrow style
      palette = @emulator.palette
      attributes = narrowed.attributes

      Look.new foreground: resolve(narrowed.foreground, palette),
        background: resolve(narrowed.background, palette),
        underline_color: resolve(narrowed.underline_color, palette),
        underline: narrowed.underline.value.to_i,
        bold: attributes.bold?,
        italic: attributes.italic?,
        faint: attributes.faint?,
        blink: attributes.slow_blink? || attributes.rapid_blink?,
        inverse: attributes.reverse?,
        invisible: attributes.conceal?,
        strikethrough: attributes.strike?,
        overline: attributes.overline?
    end

    # What this session's emulator would show for *color*, narrowed and
    # resolved the way `#look` does it, or `nil` for the terminal's default.
    def shown(color : TermBuf::Color) : Color?
      resolve narrow(TermBuf::Style::DEFAULT.fg(color)).foreground, @emulator.palette
    end

    # *style* as the terminal's capabilities let the painter emit it.
    #
    # Terminal keeps its own encoder private, so this one is built from the
    # same capabilities and rebuilt when they change.
    private def narrow(style : TermBuf::Style) : TermBuf::Style
      narrower = @narrower
      unless narrower && narrower.capabilities == @terminal.capabilities
        narrower = @narrower = TermBuf::Encoder.new(@styles, @terminal.capabilities, @columns, @rows)
      end

      narrower.effective @styles.id(style)
    end

    private def resolve(color : TermBuf::Color, palette : Array(Color)) : Color?
      case color.kind
      in .default? then nil
      in .indexed? then palette[color.index]
      in .rgb?     then Color.new color.red.to_u8, color.green.to_u8, color.blue.to_u8
      end
    end

    # Puts *slice* where the application reads its input, exactly as given.
    #
    # The escape hatch under `#type` and `#press`, for a spec that means to
    # send a specific sequence rather than a keystroke.
    #
    # Only writes the input. The application sees it at the next `#step` or
    # `#events`, so a spec can send several keys within one turn.
    def bytes(slice : Bytes) : Nil
      @keyboard.write slice
      @keyboard.flush
    end

    # :ditto:
    def bytes(text : String) : Nil
      bytes text.to_slice
    end

    # Types *text*, one grapheme cluster at a time, as the bytes Ghostty would
    # send for each.
    #
    # The encoder is synchronised to the emulator before every keystroke, so an
    # application that has turned on the Kitty keyboard protocol is typed at in
    # that protocol without the spec having to know.
    #
    # Only writes the input. The application sees it at the next `#step` or
    # `#events`, so a spec can send several keys within one turn.
    def type(text : String) : Nil
      @emulator.keys.type(text) { |encoded| bytes encoded }
    end

    # Presses one key, named the way `TermBuf::Key.parse` names it: `"Enter"`,
    # `"Ctrl+W"`, `"Shift+Tab"`, `"Alt+Left"`.
    #
    # Only writes the input. The application sees it at the next `#step` or
    # `#events`, so a spec can send several keys within one turn.
    def press(key : String) : Nil
      bytes @emulator.keys.encode(key)
    end

    # :ditto:
    def press(key : TermBuf::Key) : Nil
      bytes @emulator.keys.encode(key)
    end

    # Pastes *text*, bracketed when the application has asked for bracketed
    # paste and plain when it has not, which is the decision a terminal makes
    # rather than the person pasting.
    #
    # Only writes the input. The application sees it at the next `#step` or
    # `#events`, so a spec can send several keys within one turn.
    def paste(text : String) : Nil
      bytes @emulator.paste(text)
    end

    # Resizes both ends: the emulator reflows, and the application is told.
    def resize(columns : Int32, rows : Int32) : Nil
      @columns = columns
      @rows = rows
      @emulator.resize columns, rows
      @terminal.window_resized TermBuf::ScreenSize.new(columns, rows)
      pin_cell_size
    end

    # Lets the application's fibres run until nothing more is happening.
    #
    # Bytes written to the pipe are turned into events by a fibre of the input
    # stream's own, so a spec that wrote and then looked would be looking too
    # early. This yields until the work has drained, with a deadline so that an
    # application which never settles fails its spec instead of hanging.
    #
    # *quiet* is how many consecutive empty rounds count as settled. More than
    # one, because a handler that arms a timer or sends a message produces
    # another round after an empty one.
    def settle(quiet : Int32 = 3, & : -> Int32) : Int32
      handled = 0
      still = 0
      limit = Time.instant + @deadline

      while still < quiet
        if Time.instant > limit
          raise Timeout.new "the application was still busy after #{@deadline}"
        end

        took = yield
        handled += took
        still = took.zero? ? still + 1 : 0
        Fiber.yield
      end

      handled
    end

    # Everything the terminal has turned the typed bytes into, in order.
    #
    # What an application that does not use the widget layer needs. It waits
    # for the input stream to catch up, the same way `#settle` does, and then
    # hands over the events rather than dispatching them.
    #
    #     session.bytes "\e[A"
    #     event = session.events.first.as TermBuf::Events::Key
    #     event.key.name.up?             # => true
    #
    # A widget application should use `#step` instead, which delivers these to
    # the tree rather than taking them out of its way.
    def events(quiet : Int32 = 3) : Array(TermBuf::Event)
      taken = [] of TermBuf::Event

      settle(quiet) do
        found = 0

        while event = waiting
          taken << event
          found += 1
        end

        found
      end

      taken
    end

    # One event, or `nil` when none is queued right now.
    private def waiting : TermBuf::Event?
      select
      when event = @terminal.events.receive?
        event
      else
        nil
      end
    end

    # Closes the device. Idempotent, so an ensure block may call it twice.
    def close : Nil
      return if @closed
      @closed = true

      @terminal.close
      @keyboard.close
      @reader.close
      @emulator.close
    end

    @closed = false
    @reader : IO::FileDescriptor
    @styles = TermBuf::StyleTable.new
    @narrower : TermBuf::Encoder? = nil

    # Raised when the application does not settle inside the deadline.
    class Timeout < Exception
    end
  end
end
