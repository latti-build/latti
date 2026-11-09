-- | Tests for "Latti.Depfile": one case per form a dependency file, a
-- makefile of @ghc -M@ or an interface dump takes, each as the program
-- writes it (the texts are copied from GCC 15, GHC 9.12.2's @-M@ and its
-- @-ddump-hi@), and one per way a dump's path is formed. A path the
-- module builds has the platform's separators, so its expected value is
-- written with @/@ and normalised.
module Main (main) where

import Control.Monad (unless)
import Latti.Depfile
import System.Exit (exitFailure)
import System.FilePath (normalise)

main :: IO ()
main = do
    results <- mapM runCase cases
    let failures = length (filter not results)
    unless (failures == 0) $ do
        putStrLn (show failures ++ " of " ++ show (length results) ++ " cases failed")
        exitFailure
    putStrLn (show (length results) ++ " cases passed")

data Case = forall a. (Eq a, Show a) => Case String a a

runCase :: Case -> IO Bool
runCase (Case name actual expected)
    | actual == expected = return True
    | otherwise = do
        putStrLn ("FAIL " ++ name)
        putStrLn ("  expected: " ++ show expected)
        putStrLn ("  actual:   " ++ show actual)
        return False

cases :: [Case]
cases =
    [ Case
        "GCC: one target, continued lines"
        ( parseMakefile
            ( unlines
                [ "dist/cbits/answer.o: \\"
                , " cbits/answer.c /usr/include/stdc-predef.h \\"
                , " /ghc/lib/rts-1.0.2/include/ghcversion.h \\"
                , " include/answer.h"
                ]
            )
        )
        [Rule ["dist/cbits/answer.o"] ["cbits/answer.c", "/usr/include/stdc-predef.h", "/ghc/lib/rts-1.0.2/include/ghcversion.h", "include/answer.h"]]
    , Case
        "GCC: a space and a dollar escaped"
        (parseMakefile "a.o: my\\ dir/a.c cost$$.h\n")
        [Rule ["a.o"] ["my dir/a.c", "cost$.h"]]
    , Case
        "a drive letter is not the separator"
        (parseMakefile "C:/x/a.o: C:/x/a.c\n")
        [Rule ["C:/x/a.o"] ["C:/x/a.c"]]
    , Case
        "ghc -M: comments, a separate colon, one dependency a line"
        ( parseMakefile
            ( unlines
                [ "# DO NOT DELETE: Beginning of Haskell dependencies"
                , "out/A.o : src/A.hs"
                , "out/A.o : include/conf.h"
                , "out/B.o : src/B.hs"
                , "out/B.o : out/A.hi"
                , "# DO NOT DELETE: End of Haskell dependencies"
                ]
            )
        )
        [ Rule ["out/A.o"] ["src/A.hs"]
        , Rule ["out/A.o"] ["include/conf.h"]
        , Rule ["out/B.o"] ["src/B.hs"]
        , Rule ["out/B.o"] ["out/A.hi"]
        ]
    , Case
        "interfaces of every way, and their boot forms"
        (map isInterfaceFile ["A.hi", "A.dyn_hi", "A.p_hi", "A.hi-boot", "A.dyn_hi-boot", "A.hs", "a.h", "hi.c", "chi.h"])
        [True, True, True, True, True, False, False, False, False]
    , Case
        "what the modules read: sources and includes, once each, no interfaces"
        ( moduleDependencies
            [ Rule ["out/A.o"] ["src/A.hs"]
            , Rule ["out/A.o"] ["include/conf.h"]
            , Rule ["out/B.o"] ["src/B.hs"]
            , Rule ["out/B.o"] ["out/A.hi"]
            , Rule ["out/B.o"] ["include/conf.h"]
            , Rule ["out/C.o-boot"] ["src/C.hs-boot"]
            ]
        )
        ["src/A.hs", "include/conf.h", "src/B.hs", "src/C.hs-boot"]
    , Case
        "each module's source: the first rule of its object, no boot module"
        ( moduleSources
            [ Rule ["out/A.o"] ["src/A.hs"]
            , Rule ["out/A.o"] ["include/conf.h"]
            , Rule ["out/C.o-boot"] ["src/C.hs-boot"]
            , Rule ["out/B.o"] ["src/B.hs"]
            , Rule ["out/B.o"] ["out/A.hi"]
            ]
        )
        [("out/A.o", "src/A.hs"), ("out/B.o", "src/B.hs")]
    , Case
        "a dump under the dump directory, every way"
        (dumpFiles "/p" "/p/dist/dump" "src/A.hs")
        ( map normalise
            [ "/p/dist/dump/src/A.dump-hi"
            , "/p/dist/dump/src/A.dyn.dump-hi"
            , "/p/dist/dump/src/A.p.dump-hi"
            , "/p/dist/dump/src/A.p_dyn.dump-hi"
            , "/p/src/A.dump-hi"
            , "/p/src/A.dyn.dump-hi"
            , "/p/src/A.p.dump-hi"
            , "/p/src/A.p_dyn.dump-hi"
            ]
        )
    , Case
        "a source above the package climbs the padded dump directory"
        (take 1 (dumpFiles "/r/p" "/r/dist/u/dump-hi/_" "../shared/A.hs"))
        (map normalise ["/r/dist/u/dump-hi/shared/A.dump-hi"])
    , Case
        "an absolute source: the dump is beside it"
        (take 1 (dumpFiles "/r/p" "/r/dist/u/dump-hi" "/r/dist/u/build/autogen/Paths_p.hs"))
        (map normalise ["/r/dist/u/build/autogen/Paths_p.dump-hi"])
    , Case
        "the files a dump's splices declared"
        ( dependentFiles
            ( unlines
                [ "  usages:"
                , "    import  -/  Language.Haskell.TH.Syntax 0c0b1ab1"
                , "    addDependentFile \"data.txt\" 249c850f62ea50feb918b095fc56d763"
                , "    addDependentFile \"my dir/out/TH.dyn_o\" 481816b4963d83231f3623dd8e5b393b"
                , "  exports:"
                ]
            )
        )
        ["data.txt", "my dir/out/TH.dyn_o"]
    , Case
        "a path against a directory, with . and .. taken back"
        (map (resolvePath "/r/p") ["src/A.hs", "./src/A.hs", "../dist/x.h", "/usr/include/a/../b.h", "/g/lib/../lib/x.h"])
        (map normalise ["/r/p/src/A.hs", "/r/p/src/A.hs", "/r/dist/x.h", "/usr/include/b.h", "/g/lib/x.h"])
    , Case
        "one target's dependency file, escaped"
        (renderDepfile "out/x.dyndep" ["/r/a b.h", "/r/c$.h"])
        "out/x.dyndep: \\\n  /r/a\\ b.h \\\n  /r/c$$.h\n"
    , Case
        "a dependency file reads back as it was written"
        (parseMakefile (renderDepfile "out/x.dyndep" ["/r/a b.h", "/r/c$.h", "/r/#d.h"]))
        [Rule ["out/x.dyndep"] ["/r/a b.h", "/r/c$.h", "/r/#d.h"]]
    ]
