
with Framewise.Shell;

package body Framewise.Plan is

   function Sec (T : Time) return String;
   function Img (N : Natural) return String;
   procedure Select_Tracks (S : Sequence; VT, ATr : out Track_Id);

   function Sec (T : Time) return String is
      --  Seconds with five decimal places for FFmpeg.
      Whole : constant Time := T / Timebase;
      Frac  : constant Time :=
        (T mod Timebase) * 100_000 / Timebase;
      W : constant String := Time'Image (Whole);
      F : constant String := Time'Image (Frac + 100_000);
   begin
      return
        W (W'First + 1 .. W'Last) & "." &
        F (F'First + 2 .. F'Last);
   end Sec;

   function Img (N : Natural) return String is
      S : constant String := Natural'Image (N);
   begin
      return S (S'First + 1 .. S'Last);
   end Img;

   --  Find a video track to determine whether rendering is possible,
   --  and retain the existing selection behavior for audio.
   --  Video rendering itself now includes ALL video-capable tracks.
   procedure Select_Tracks
     (S : Sequence; VT, ATr : out Track_Id)
   is
   begin
      VT := 0;
      ATr := 0;

      for T in S.Tracks'Range loop
         if S.Tracks (T).Used
           and then S.Tracks (T).Count > 0
         then
            if VT = 0
              and then S.Tracks (T).Kind in Video | Both
            then
               VT := T;

            elsif ATr = 0
              and then S.Tracks (T).Kind in Audio | Both
            then
               ATr := T;
            end if;
         end if;
      end loop;
   end Select_Tracks;

   ---------------------
   -- Output_Duration --
   ---------------------

   function Output_Duration (S : Sequence) return Time is
      VT, ATr : Track_Id;
      Result : Time := 0;
   begin
      Select_Tracks (S, VT, ATr);

      --  Include the end of every populated video track.
      if VT /= 0 then
         for T in S.Tracks'Range loop
            if S.Tracks (T).Used
              and then S.Tracks (T).Count > 0
              and then S.Tracks (T).Kind in Video | Both
            then
               Result :=
                 Time'Max (Result, Track_End (S, T));
            end if;
         end loop;
      end if;

      --  Preserve the selected audio track's contribution.
      if ATr /= 0 then
         Result :=
           Time'Max (Result, Track_End (S, ATr));
      end if;

      return Result;
   end Output_Duration;

   --------------
   -- Generate --
   --------------

   procedure Generate
     (S      : Sequence;
      Cfg    : Settings;
      Output : String;
      Plan   : out String;
      Last   : out Natural;
      Ok     : out Boolean;
      Progress_File : String := "")
   is
      P : Natural := Plan'First - 1;

      --  Each source is passed to FFmpeg once, even when multiple
      --  timeline clips reference it.
      Input_Of :
        array (Source_Id range 1 .. Max_Sources) of Integer :=
          [others => -1];

      Inputs : Natural := 0;

      VT, ATr : Track_Id := 0;

      Video_Clips : Natural := 0;
      Clip_Number : Natural := 0;

      Total_Duration : Time := 0;

      procedure Put (Str : String);

      procedure Emit_Audio_Track (T : Track_Id);

      -----------
      -- Put --
      -----------

      procedure Put (Str : String) is
      begin
         if Ok
           and then P + Str'Length <= Plan'Last
         then
            Plan (P + 1 .. P + Str'Length) := Str;
            P := P + Str'Length;
         else
            Ok := False;
         end if;
      end Put;

      ----------------------
      -- Emit_Audio_Track --
      ----------------------

      procedure Emit_Audio_Track (T : Track_Id) is
         Tr : Track renames S.Tracks (T);

         Cursor : Time := 0;
         Parts : Natural := 0;

         function Tag (I : Natural) return String is
           ("a" & Img (I));
      begin
         for I in 1 .. Tr.Count loop
            declare
               C : Clip renames Tr.Clips (I);
            begin
               --  Fill gaps between audio clips with silence.
               if C.Start > Cursor then
                  Parts := Parts + 1;

                  Put
                    ("anullsrc=r=" &
                     Img (Cfg.Sample_Rate) &
                     ":cl=stereo,atrim=duration=" &
                     Sec (C.Start - Cursor) &
                     "[" & Tag (Parts) & "];");
               end if;

               Parts := Parts + 1;

               Put
                 ("[" & Img (Input_Of (C.Src)) &
                  ":a]atrim=start=" & Sec (C.Src_In) &
                  ":end=" & Sec (C.Src_Out) &
                  ",asetpts=PTS-STARTPTS" &
                  "[" & Tag (Parts) & "];");

               Cursor := Ends (C);
            end;
         end loop;

         --  If video continues after the audio ends, append silence.
         if Cursor < Total_Duration then
            Parts := Parts + 1;

            Put
              ("anullsrc=r=" &
               Img (Cfg.Sample_Rate) &
               ":cl=stereo,atrim=duration=" &
               Sec (Total_Duration - Cursor) &
               "[" & Tag (Parts) & "];");
         end if;

         for I in 1 .. Parts loop
            Put ("[" & Tag (I) & "]");
         end loop;

         Put
           ("concat=n=" & Img (Parts) &
            ":v=0:a=1[aout];");
      end Emit_Audio_Track;

   begin
      Ok := True;
      Last := Plan'First - 1;
      Plan := [others => ' '];

      Select_Tracks (S, VT, ATr);

      --  An export still requires at least one video clip.
      if VT = 0 then
         Ok := False;
         return;
      end if;

      Total_Duration := Output_Duration (S);

      if Total_Duration = 0 then
         Ok := False;
         return;
      end if;

      --  Count every video clip on every video-capable track.
      for T in S.Tracks'Range loop
         if S.Tracks (T).Used
           and then S.Tracks (T).Kind in Video | Both
         then
            Video_Clips :=
              Video_Clips + Natural (S.Tracks (T).Count);
         end if;
      end loop;

      if Video_Clips = 0 then
         Ok := False;
         return;
      end if;

      --  Build the FFmpeg command.
      Put ("ffmpeg -y -hide_banner -loglevel error");

      if Progress_File'Length > 0 then
         Put
           (" -nostats -stats_period 0.2 -progress " &
            Shell.Quote_Path (Progress_File));
      end if;

      --  Include sources referenced by ANY video track or by
      --  the selected audio track.
      for Src in S.Sources'Range loop
         if S.Sources (Src).Used then
            declare
               Used : Boolean := False;
            begin
               for T in S.Tracks'Range loop
                  if S.Tracks (T).Used
                    and then
                      (S.Tracks (T).Kind in Video | Both
                       or else T = ATr)
                  then
                     for I in 1 .. S.Tracks (T).Count loop
                        if S.Tracks (T).Clips (I).Src = Src then
                           Used := True;
                           exit;
                        end if;
                     end loop;
                  end if;

                  exit when Used;
               end loop;

               if Used then
                  Input_Of (Src) := Inputs;
                  Inputs := Inputs + 1;

                  Put
                    (" -i " &
                     Shell.Quote_Path
                       (Image (S.Sources (Src).File)));
               end if;
            end;
         end if;
      end loop;

      Put (" -filter_complex """);

      --  Start with a black background lasting for the entire edit.
      --  This fills gaps where no video track has an active clip.
      Put
        ("color=c=black:size=" &
         Img (Cfg.Width) & "x" &
         Img (Cfg.Height) &
         ":rate=" & Img (Cfg.FPS) &
         ":duration=" & Sec (Total_Duration) &
         ",format=yuv420p[vbase0];");

      --  Composite all video clips onto the background.
      --
      --  Iterate tracks in reverse so lower tracks are rendered first.
      --  Earlier tracks (visually higher) are overlaid last and therefore
      --  take priority when clips overlap in time.
      for T in reverse S.Tracks'Range loop
         if S.Tracks (T).Used
           and then S.Tracks (T).Kind in Video | Both
         then
            for I in 1 .. S.Tracks (T).Count loop
               declare
                  C : Clip renames S.Tracks (T).Clips (I);
               begin
                  Clip_Number := Clip_Number + 1;

                  declare
                     Clip_Tag : constant String :=
                       "vclip" & Img (Clip_Number);

                     Previous_Tag : constant String :=
                       "vbase" & Img (Clip_Number - 1);

                     Next_Tag : constant String :=
                       (if Clip_Number = Video_Clips then
                           "vout"
                        else
                           "vbase" & Img (Clip_Number));
                  begin
                     --  Trim the source window and shift its timestamps
                     --  to its actual position on the global timeline.
                     Put
                       ("[" & Img (Input_Of (C.Src)) &
                        ":v]trim=start=" & Sec (C.Src_In) &
                        ":end=" & Sec (C.Src_Out) &
                        ",setpts=PTS-STARTPTS+" &
                        Sec (C.Start) & "/TB" &
                        ",scale=" &
                        Img (Cfg.Width) & ":" &
                        Img (Cfg.Height) &
                        ",fps=" & Img (Cfg.FPS) &
                        "[" & Clip_Tag & "];");

                     --  Overlay this clip onto the previous result.
                     --
                     --  eof_action=pass and repeatlast=0 ensure the
                     --  last frame does not remain visible after the
                     --  clip finishes.
                     Put
                       ("[" & Previous_Tag & "][" &
                        Clip_Tag & "]" &
                        "overlay=x=0:y=0" &
                        ":shortest=0" &
                        ":repeatlast=0" &
                        ":eof_action=pass" &
                        "[" & Next_Tag & "];");
                  end;
               end;
            end loop;
         end if;
      end loop;

      --  Keep the existing single-audio-track renderer for now.
      if ATr /= 0 then
         Emit_Audio_Track (ATr);
      end if;

      --  Remove the trailing semicolon from the filter graph.
      if P >= Plan'First and then Plan (P) = ';' then
         P := P - 1;
      end if;

      Put (""" -map ""[vout]""");

      if ATr /= 0 then
         Put (" -map ""[aout]""");
      end if;

      Put
        (" -r " & Img (Cfg.FPS) &
         " -pix_fmt yuv420p " &
         Shell.Quote_Path (Output));

      Last := P;
   end Generate;

end Framewise.Plan;
