import System.Exit
import WithSplit

main :: IO ()
main = if parts "a,b" == ["a", "b"] then exitSuccess else exitFailure
