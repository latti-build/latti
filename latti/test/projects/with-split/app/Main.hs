import System.Environment (getArgs)
import System.Exit (ExitCode (..), exitWith)
import WithSplit

-- With an argument N, exit with status N, so that the status latti run
-- exits with can be checked.
main :: IO ()
main = do
    putStrLn (unwords (parts "a,b"))
    args <- getArgs
    case args of
        [n] -> exitWith (ExitFailure (read n))
        _ -> pure ()
