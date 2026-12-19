"""Run with the Python interpreter included with KiCad 9."""
import pcbnew,sys
board=pcbnew.LoadBoard(sys.argv[1])
pcbnew.ZONE_FILLER(board).Fill(board.Zones())
pcbnew.SaveBoard(sys.argv[1],board)
