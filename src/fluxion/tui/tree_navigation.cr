module Fluxion::TUI
  # Cursor movement over a fold tree, shared by the selector and the run screen
  # so that a key means the same motion on both.
  #
  # The including screen says how many rows there are and which of them are
  # phase headings, and decides what a move does in its focused pane (`move`)
  # and what putting the cursor somewhere does (`move_to`).
  module TreeNavigation
    # A page is a screenful, but the screen height is only known at render
    # time, so this is the last one drawn. Ten is the fallback for a key
    # pressed before the first frame.
    @page = 10

    private abstract def row_count : Int32
    private abstract def heading?(index : Int32) : Bool
    private abstract def move(delta : Int32) : Nil
    private abstract def move_to(index : Int32) : Nil

    private def page : Int32
      {@page, 1}.max
    end

    # The action of a key that is not a character, where both screens agree on
    # it.
    private def action_for(code) : ActionKind?
      case code
      when .up?    then ActionKind::NavigateUp
      when .down?  then ActionKind::NavigateDown
      when .left?  then ActionKind::Collapse
      when .right? then ActionKind::Expand
      when .home?  then ActionKind::NavigateTop
      when .end?   then ActionKind::NavigateBottom
      when .tab?   then ActionKind::FocusNextPane
      end
    end

    # Carries out a motion. False when the action is not one.
    private def navigate(action : ActionKind) : Bool
      case action
      when .navigate_up?             then move(-1)
      when .navigate_down?           then move(1)
      when .navigate_top?            then move_to(0)
      when .navigate_bottom?         then move_to({row_count - 1, 0}.max)
      when .navigate_half_page_down? then move(page // 2)
      when .navigate_half_page_up?   then move(-(page // 2))
      when .navigate_next_group?     then jump_group(1)
      when .navigate_previous_group? then jump_group(-1)
      else                                return false
      end
      true
    end

    # Moves to the next or previous phase heading, which is the motion you want
    # in a profile whose phases are longer than the screen.
    private def jump_group(direction : Int32) : Nil
      count = row_count
      return if count == 0

      index = @cursor + direction
      while 0 <= index < count
        return move_to(index) if heading?(index)
        index += direction
      end
      move_to(direction > 0 ? count - 1 : 0)
    end
  end
end
