--  framewise: the command-line front end.
--
--     framewise_cli                 REPL on stdin, one response line per command
--     framewise_cli -I | -interactive   numbered menu
--     framewise_cli edit.fw          run a file, then keep reading stdin
--     framewise_cli -c "load edit.fw" -c "plan out.mp4"
--
--  This program contains no modeling logic. It reads lines, hands them
--  to Framewise.Session.Execute, prints the response. That is the design:
--  the GUI is the same thing with a picture. An agent is the same thing
--  with a pipe.
--
--  Exit status is the number of failed commands, capped at 255, so a
--  script that goes wrong is visible to whatever ran it.

with Ada.Command_Line; use Ada.Command_Line;
with Ada.Text_IO;      use Ada.Text_IO;
with Framewise.Session;
with Framewise_Menu;

procedure Framewise_CLI is
   package FS renames Framewise.Session;

   S        : FS.Session;
   R        : FS.Response;
   Failures : Natural := 0;
   I        : Positive := 1;

   procedure Run (Line : String) is
   begin
      FS.Execute (S, Line, R);
      Put_Line (FS.Image (R));
      Flush;
      if not R.Ok then
         Failures := Natural'Min (Failures + 1, 255);
      end if;
   end Run;

begin
   if Argument_Count > 0
     and then (Argument (1) = "-I" or else Argument (1) = "-interactive")
   then
      if Argument_Count /= 1 then
         Put_Line (Standard_Error, "Usage: framewise_cli [-I | -interactive]");
         Set_Exit_Status (Failure);
      else
         Framewise_Menu;
      end if;
      return;
   end if;

   while I <= Argument_Count loop
      if Argument (I) = "-c" and then I < Argument_Count then
         Run (Argument (I + 1));
         I := I + 2;
      else
         Run ("load " & Argument (I));
         I := I + 1;
      end if;
   end loop;

   if Argument_Count = 0 or else Argument (1) /= "-c" then
      while not End_Of_File loop
         Run (Get_Line);
      end loop;
   end if;

   Set_Exit_Status (Exit_Status (Failures));
end Framewise_CLI;
