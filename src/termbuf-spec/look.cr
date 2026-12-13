module TermBuf::Spec
  # Everything a `Cell` can say about how it looks, apart from its text.
  #
  # `Cell#look` gives what the emulator holds, and `Session#look` gives what
  # it would hold for a cell drawn in a given `TermBuf::Style`. Comparing the
  # two is how a spec checks a style without knowing how the terminal narrowed
  # it or which palette resolved it:
  #
  #     cell = session.screen.cell_at "Name"
  #     cell.look.should eq session.look(header_style)
  #
  # A `nil` colour means the terminal's default, as it does on a cell.
  struct Look
    getter foreground : Color?
    getter background : Color?
    getter underline_color : Color?

    # Which underline, in the SGR 4 sense. See `Cell#underline`.
    getter underline : Int32

    getter? bold : Bool
    getter? italic : Bool
    getter? faint : Bool
    getter? blink : Bool
    getter? inverse : Bool
    getter? invisible : Bool
    getter? strikethrough : Bool
    getter? overline : Bool

    def initialize(*,
                   @foreground : Color? = nil,
                   @background : Color? = nil,
                   @underline_color : Color? = nil,
                   @underline : Int32 = 0,
                   @bold : Bool = false,
                   @italic : Bool = false,
                   @faint : Bool = false,
                   @blink : Bool = false,
                   @inverse : Bool = false,
                   @invisible : Bool = false,
                   @strikethrough : Bool = false,
                   @overline : Bool = false)
    end

    def_equals_and_hash foreground, background, underline_color, underline,
      bold?, italic?, faint?, blink?, inverse?, invisible?, strikethrough?, overline?

    # Whether this is how an unstyled cell looks.
    def default? : Bool
      self == Look.new
    end

    # Names only what differs from an unstyled cell, so that two looks in a
    # failure message differ visibly in the field that does.
    #
    #     Look(foreground: #cd0000, underline: 1, bold)
    def to_s(io : IO) : Nil
      io << "Look("
      fields = [] of String
      fields << "foreground: #{foreground}" if foreground
      fields << "background: #{background}" if background
      fields << "underline_color: #{underline_color}" if underline_color
      fields << "underline: #{underline}" unless underline.zero?

      {% for flag in %w[bold italic faint blink inverse invisible strikethrough overline] %}
        fields << {{ flag }} if {{ flag.id }}?
      {% end %}

      io << (fields.empty? ? "default" : fields.join(", ")) << ')'
    end

    def inspect(io : IO) : Nil
      to_s io
    end
  end
end
